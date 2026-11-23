import Foundation

/// Coalesces pane requests; the helper also serializes startup across app processes.
public actor LocalServerService {
  public static let shared = LocalServerService()
  /// Receives the most recently reached server ID on assignment and future IDs before
  /// `ensureRunning` or `restart` returns. Shells use this ID to reach local control.
  @MainActor public static var serverReady: ((String) -> Void)? {
    didSet {
      if let lastReachedServerID { serverReady?(lastReachedServerID) }
    }
  }
  @MainActor private static var lastReachedServerID: String?
  private var pending: [String: Task<Reached, Error>] = [:]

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

  /// Returns whether the server it reached was built from other sources than the bundled one,
  /// or its executable has been replaced since it started.
  @discardableResult
  public func ensureRunning(socketPath: String) async throws -> Bool {
    if let task = pending[socketPath] { return try await report(task.value) }
    let task = Task.detached { try Self.runHelper("--ensure", socketPath: socketPath) }
    pending[socketPath] = task
    defer { pending[socketPath] = nil }
    return try await report(task.value)
  }

  /// Replaces an outdated or incompatible server with the bundled one, ending the shells it owns.
  public func restart(socketPath: String) async throws {
    try await report(Task.detached { try Self.runHelper("--restart", socketPath: socketPath) }.value)
  }

  @discardableResult
  private func report(_ reached: Reached) async -> Bool {
    await MainActor.run {
      Self.lastReachedServerID = reached.id
      Self.serverReady?(reached.id)
    }
    return reached.outdated
  }

  private static func runHelper(_ mode: String, socketPath: String) throws -> Reached {
    let executable = helperExecutable
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw ServiceError("The bundled terminal server is missing. Rebuild Ibudo.")
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = [mode, "--socket", socketPath, "--state-dir",
      URL(fileURLWithPath: socketPath).deletingLastPathComponent().path]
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
  public nonisolated static func closeResetTerminals(_ ids: [String], socketPath: String) throws {
    let process = Process()
    process.executableURL = helperExecutable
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

  private struct ServiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
