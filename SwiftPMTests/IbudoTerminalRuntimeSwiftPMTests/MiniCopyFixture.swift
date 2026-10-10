import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime

/// Owns only UUID-named local/remote fixtures and dedicated SSH masters.
@MainActor
final class MiniCopyFixture {
  let local: URL
  let remote: String
  let registry: TerminalRuntimeRegistry
  private let runtime: SSHRemoteCapabilityRuntimeCoordinator
  private let helper: URL
  private let digest: String
  private var stores: [SSHRemoteCapabilityStore] = []
  private var connections: [SSHOwnedConnection] = []
  private var masters: [Process] = []
  private var installed = false

  init() throws {
    let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let name = "ibudo-copy-acceptance-" + UUID().uuidString
    local = repo.appending(path: ".build/" + name)
    remote = "/tmp/" + name
    let bundle = repo.appending(path: "Ibudo/remote-helpers")
    let artifact = try SSHRemoteHelperBundleLocator(rootURL: bundle).load().select(platform: .darwinARM64)
    helper = bundle.appending(path: artifact.selection.path)
    digest = artifact.selection.sha256
    runtime = SSHRemoteCapabilityRuntimeCoordinator(bundleRootURL: bundle)
    registry = TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter(), sshRemoteCapabilityRuntime: runtime)
  }

  func install() throws {
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    _ = try ssh("mkdir -m 700 " + Self.quote(remote))
    installed = true
    _ = try ssh("mkdir " + Self.quote(remote + "/source") + " " + Self.quote(remote + "/destination"))
    _ = try Self.run("/usr/bin/scp", ["-q", "-o", "BatchMode=yes", helper.path, "mini:" + remote + "/helper"])
  }

  func connect(pane: PaneContentID) async throws -> SSHCapturedUploadSession {
    let profile = try SSHProfile(displayName: "mini", address: "mini", createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let base = try SSHArgvBuilder().buildInvocation(for: identity)
    let connection = try SSHOwnedConnection(base: base)
    connections.append(connection)
    let master = Process()
    master.executableURL = URL(filePath: "/usr/bin/ssh")
    master.arguments = ["-M", "-N", "-S", connection.socketPath, "-o", "ControlPersist=no",
                        "-o", "BatchMode=yes", "-o", "ConnectTimeout=10"] + base.arguments
    master.standardInput = FileHandle.nullDevice
    master.standardOutput = FileHandle.nullDevice
    master.standardError = FileHandle.nullDevice
    try master.run()
    masters.append(master)
    let environment = ProcessInfo.processInfo.environment
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { try await connection.waitUntilAuthenticated(environment: environment) }
      group.addTask {
        try await Task.sleep(for: .seconds(15))
        throw SSHFileUploadError.staleSession
      }
      defer { group.cancelAll() }
      _ = try await group.next()
    }
    let process = registry.sshProcessLifecycleStore.beginGeneration(for: pane)
    registry.sshProcessLifecycleStore.apply(.execSucceeded, paneContentID: pane, generation: process.generation)
    registry.entries[pane] = Entry(paneContentID: pane, state: .running, isSSH: true)
    let generation = SSHCapabilityConnectionGeneration()
    let channel = SSHRemoteCWDChannel()
    registry.sshRemoteCWDBindings[pane] = .init(
      processGeneration: process.generation, channel: channel, launchIdentity: identity,
      capabilityEnvironment: environment, ownedConnection: connection)
    let remoteHelper = remote + "/helper"
    let factory: @Sendable (SSHCapabilityProcessRole, String) async throws -> any SSHRemoteHelperStreamingHandle = {
      role, command in
      try await SSHCapabilityProcessAdapter().startStreamingForTesting(
        executablePath: base.executable,
        arguments: connection.slaveArguments(["-T", "-o", "BatchMode=yes"] + base.arguments)
          + ["exec " + Self.quote(remoteHelper) + " " + command],
        environment: environment,
        identity: .init(paneContentID: pane, generation: generation, role: role))
    }
    let primaryIO = try await factory(.primary, "serve --stdio --transport primary")
    let filesystemIO: any SSHRemoteHelperStreamingHandle
    do { filesystemIO = try await factory(.filesystem, "serve --stdio --transport filesystem") }
    catch { primaryIO.cancel(); throw error }
    let primary = SSHRemoteCapabilityProtocolTransport(
      paneContentID: pane, generation: generation, transport: .primary,
      platform: .darwinARM64, buildDigest: digest, io: primaryIO)
    let filesystem = SSHRemoteCapabilityProtocolTransport(
      paneContentID: pane, generation: generation, transport: .filesystem,
      platform: .darwinARM64, buildDigest: digest, io: filesystemIO)
    let store = SSHRemoteCapabilityStore(
      paneContentID: pane, processGeneration: process.generation, generation: generation,
      remoteCWDChannel: channel, launchIdentity: identity, primary: primary, filesystem: filesystem)
    stores.append(store)
    try await store.start()
    await store.installMiniCopyUploadFactory { command in try await factory(.upload, command.rawValue) }
    let snapshot = await store.snapshot
    registry.sshRemoteCapabilityGenerations[pane] = generation
    registry.sshRemoteCapabilitySnapshots[pane] = snapshot
    runtime.entries[pane] = .init(
      processGeneration: process.generation, generation: generation, remoteCWDChannel: channel,
      launchIdentity: identity, handler: { _ in }, diagnosticHandler: { _ in }, remoteCWDHandler: { _ in },
      pendingRemoteToolDiagnostics: [], remoteToolRevision: 0, snapshot: snapshot, store: store)
    return try registry.captureUploadSession(pane)
  }

  func close() async {
    for store in stores { await store.end() }
    for connection in connections { connection.close() }
    for master in masters where master.isRunning { master.terminate() }
    if installed {
      do { _ = try ssh("rm -rf -- " + Self.quote(remote)) }
      catch { print("Mini copy fixture cleanup failed: " + remote) }
    }
    try? FileManager.default.removeItem(at: local)
  }

  func ssh(_ command: String) throws -> String {
    try Self.run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "mini", command])
  }

  nonisolated static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func run(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw SSHFileUploadError.helperUnavailable }
    return String(decoding: bytes, as: UTF8.self)
  }
}

private extension SSHRemoteCapabilityStore {
  func installMiniCopyUploadFactory(
    _ factory: @escaping @Sendable (SSHUploadHelperCommand) async throws -> any SSHRemoteHelperStreamingHandle
  ) { uploadFactory = factory }
}
