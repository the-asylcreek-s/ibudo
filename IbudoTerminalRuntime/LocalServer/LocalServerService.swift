import Foundation
import IbudoCore
import IbudoServices

/// Coalesces pane requests; the helper also serializes startup across app processes.
public actor LocalServerService {
  public nonisolated let socketPath: String
  public nonisolated let client: ServerServiceClient
  nonisolated let terminalList = DetachedTerminalList()
  private let namespace: String
  private let start: @Sendable () throws -> Reached
  private let probe: (@Sendable () async throws -> String?)?
  public nonisolated var protectedSocketPath: String { socketPath + ".protected" }

  public init(
    socketPath: String, namespace: String = AppStorageNamespace.defaultValue,
    client: ServerServiceClient? = nil
  ) {
    self.init(
      socketPath: socketPath, namespace: namespace, client: client,
      start: {
        try Self.runHelper("--ensure", socketPath: socketPath, namespace: namespace)
      },
      probe: {
        try await Self.probeSocket(at: socketPath)
      })
  }

  init(
    socketPath: String, namespace: String = AppStorageNamespace.defaultValue,
    client: ServerServiceClient? = nil,
    start: @escaping @Sendable () throws -> (id: String, outdated: Bool),
    probe: (@Sendable () async throws -> String?)? = nil
  ) {
    self.socketPath = socketPath
    self.namespace = namespace
    self.client =
      client ?? ServerServiceClient(transport: UnixServerServiceTransport(socketPath: socketPath))
    self.start = start
    self.probe = probe
  }

  /// Receives the most recently reached server ID on assignment and future IDs before
  /// `ensureRunning` or `restart` returns. Shells use this ID to reach local control.
  @MainActor public var serverReady: ((String) -> Void)? {
    didSet {
      if let lastReachedServerID { serverReady?(lastReachedServerID) }
    }
  }
  @MainActor private var lastReachedServerID: String?
  private var pending: Task<Reached, Error>?

  /// The embedded helper is named after the app (IbudoServer, IbudoDebugServer) so process lists tell them apart.
  nonisolated static var helperName: String {
    (Bundle.main.executableURL?.lastPathComponent ?? "Ibudo") + "Server"
  }
  public nonisolated static var helperBundle: URL {
    Bundle.main.bundleURL.appendingPathComponent(
      "Contents/Helpers/\(helperName).app", isDirectory: true)
  }
  nonisolated static var helperExecutable: URL {
    helperBundle.appendingPathComponent("Contents/MacOS/\(helperName)")
  }

  /// The running server speaks another protocol than the bundled one; only `restart` replaces it.
  public struct IncompatibleServer: Error {}
  private typealias Reached = (id: String, outdated: Bool)

  /// Fast-path probe for an already-running compatible local server, avoiding spawning the helper.
  /// Returns `false` when no server is listening; throws `IncompatibleServer` when one answers
  /// with another terminal protocol.
  public func probeRunning() async throws -> Bool {
    guard let serverID = try await probeRunningServerID() else { return false }
    await report((id: serverID, outdated: false))
    return true
  }

  /// Non-MainActor probe that returns the live server ID without waiting on MainActor. Call
  /// `recordReachedServerID(_:)` on MainActor before composing panes.
  public func probeRunningServerID() async throws -> String? {
    guard let probe else { return nil }
    return try await probe()
  }

  @MainActor
  public func recordReachedServerID(_ id: String) {
    lastReachedServerID = id
    serverReady?(id)
  }

  /// Returns whether the server it reached was built from other sources than the bundled one,
  /// or its executable has been replaced since it started.
  @discardableResult
  public func ensureRunning() async throws -> Bool {
    if let pending { return try await report(pending.value) }
    let task = Task.detached(operation: start)
    pending = task
    defer { pending = nil }
    return try await report(task.value)
  }

  /// Replaces an outdated or incompatible server with the bundled one, ending the shells it owns.
  public func restart() async throws {
    let socketPath = socketPath
    let namespace = namespace
    try await report(Task.detached {
      try Self.runHelper("--restart", socketPath: socketPath, namespace: namespace)
    }.value)
  }

  @discardableResult
  private func report(_ reached: Reached) async -> Bool {
    await MainActor.run {
      lastReachedServerID = reached.id
      serverReady?(reached.id)
    }
    return reached.outdated
  }

  private static func runHelper(_ mode: String, socketPath: String, namespace: String) throws -> Reached {
    let executable = helperExecutable
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw ServiceError("The bundled terminal server is missing. Reinstall ibùdó.")
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = [mode, "--socket", socketPath, "--state-dir",
      URL(fileURLWithPath: socketPath).deletingLastPathComponent().path, "--mac-storage",
      "--storage-namespace", namespace]
    let output = Pipe()
    let errors = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    // Each output is at most two short lines, so reading them in turn cannot block the helper.
    let result = output.fileHandleForReading.readDataToEndOfFile()
    let data = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    // The helper's status for a live server that speaks another protocol.
    if process.terminationStatus == 3 { throw IncompatibleServer() }
    guard process.terminationStatus == 0 else {
      throw ServiceError(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    let lines = String(decoding: result, as: UTF8.self).split(whereSeparator: \.isNewline)
    return (String(lines.first ?? ""), lines.dropFirst().contains("outdated"))
  }

  /// The helper acknowledges each close; failures retain the database cleanup intent.
  public nonisolated func closeResetTerminals(_ ids: [String]) throws {
    let process = Process()
    process.executableURL = Self.helperExecutable
    process.arguments = ["--close-terminals", "--socket", socketPath]
    let input = Pipe()
    let errors = Pipe()
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    try process.run()
    do {
      try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(ids))
      try input.fileHandleForWriting.close()
    } catch {
      try? input.fileHandleForWriting.close()
      process.terminate()
      process.waitUntilExit()
      throw error
    }
    let detail = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw ServiceError("Session reset cleanup failed: " + String(decoding: detail, as: UTF8.self))
    }
  }

  private static func probeSocket(at socketPath: String) async throws -> String? {
    let connection: LocalServerConnection
    do {
      connection = try await Task.detached(priority: .userInitiated) {
        try LocalServerConnection(path: socketPath, nonblockingConnect: true)
      }.value
    } catch {
      return nil
    }
    defer { connection.stop() }
    let frame: Data
    do {
      frame = try await connection.readHello()
    } catch {
      return nil
    }
    guard let hello = try? JSONDecoder().decode(ProbeHello.self, from: frame),
      hello.type == "hello",
      (hello.serverPID ?? 0) > 1
    else {
      return nil
    }
    guard let remoteRange = ServerProtocol.peerTerminalRange(
      minimum: hello.minimumProtocolVersion, current: hello.protocolVersion),
      ServerWireVersionMismatch(viewer: ServerProtocol.terminalRange, remote: remoteRange) == nil,
      let serverID = hello.serverID, !serverID.isEmpty
    else {
      throw IncompatibleServer()
    }
    return serverID
  }

  private struct ProbeHello: Decodable {
    let type: String
    let protocolVersion: Int
    let minimumProtocolVersion: Int?
    let serverID: String?
    let serverPID: Int?
  }

  private struct ServiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
