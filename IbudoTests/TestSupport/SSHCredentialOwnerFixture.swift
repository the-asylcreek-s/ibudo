import Foundation
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoStorage

/// Runs the Go owner against a disposable state directory. The owner creates `server.sqlite`
/// beside it; tests that need rows seed them through `openDatabase()` once the owner is up.
@MainActor
final class SSHCredentialOwnerFixture {
  private static var executable: URL?
  let directory: URL
  let root: URL
  let process: Process
  var socketPath: String { process.environment?["IBUDO_CREDENTIAL_FIXTURE_SOCKET"] ?? "" }
  let service: ServerSSHCredentialService
  let profiles: ServerSSHService
  let activity: ServerActivityWriter
  let activityHistory: ServerActivityService

  /// The owner stores `server.sqlite` beside the state root, which defaults to `directory/server`.
  init(directory: URL, stateRoot: URL? = nil) async throws {
    let executable = try Self.fixtureExecutable()
    self.directory = directory
    root = stateRoot ?? directory.appendingPathComponent("server", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Keep sockaddr_un short even when the test database has a long fixture path.
    let socket = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("ic-\(UUID().uuidString.prefix(8)).sock").path
    let process = Process()
    self.process = process
    process.executableURL = executable
    process.arguments = ["-test.run=^TestSSHCredentialFixtureProcess$"]
    var env = ProcessInfo.processInfo.environment
    env["IBUDO_CREDENTIAL_FIXTURE_SOCKET"] = socket
    env["IBUDO_CREDENTIAL_FIXTURE_MAC_STORAGE"] = "1"
    env["IBUDO_CREDENTIAL_FIXTURE_STATE"] = root.path
    process.environment = env
    try process.run()
    do {
      let client = ServerServiceClient(transport: UnixServerServiceTransport(socketPath: socket))
      let handshake = try await Self.waitForOwner(client: client, process: process)
      let identity = handshake.cursor.identity
      let pinned = try client.pinLocalOwner(handshake)
      service = ServerSSHCredentialService(client: pinned, owner: identity)
      profiles = ServerSSHService(client: pinned)
      let activityService = ServerActivityService(client: pinned, owner: identity)
      activityHistory = activityService
      activity = ServerActivityWriter(service: activityService, onFailure: { _ in })
    } catch {
      process.terminate()
      process.waitUntilExit()
      try? FileManager.default.removeItem(atPath: socket)
      throw error
    }
  }

  /// The owner's database, for seeding rows the RPC surface cannot create. The caller closes it.
  func openDatabase() throws -> AppDatabase {
    try AppDatabase.open(at: root.deletingLastPathComponent().appendingPathComponent("server.sqlite"))
  }

  /// Newest first, as the owner stored them. Call `activity.drain()` first.
  func recentActivity(limit: Int) async throws -> [ActivityEventRecord] {
    try await activityHistory.history(limit: limit).value
  }

  deinit {
    if process.isRunning { process.terminate() }
  }

  func stop() {
    if process.isRunning {
      process.terminate()
      process.waitUntilExit()
    }
    try? FileManager.default.removeItem(atPath: socketPath)
  }

  private static func waitForOwner(client: ServerServiceClient, process: Process) async throws
    -> ServerHandshake
  {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while process.isRunning && clock.now < deadline {
      if let hello = try? await client.handshake(),
        hello.info.directOwnerGUI == true
      {
        return hello
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw ServerServiceError.disconnected
  }

  private static func fixtureExecutable() throws -> URL {
    if let executable { return executable }
    if let bundled = Bundle(for: SSHCredentialOwnerFixture.self)
      .url(forResource: "credential-owner-fixture", withExtension: nil),
      FileManager.default.isExecutableFile(atPath: bundled.path)
    {
      executable = bundled
      return bundled
    }
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let output = repo.appendingPathComponent(".build/terminal-server/credential-owner-fixture")
    if isFixtureExecutableFresh(at: output, repo: repo) {
      executable = output
      return output
    }
    let build = Process()
    build.currentDirectoryURL = repo
    build.executableURL = repo.appendingPathComponent("scripts/build-terminal-server.sh")
    build.arguments = ["go", "test", "-c", "-o", output.path, "./internal/server"]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin"
    build.environment = env
    try build.run()
    build.waitUntilExit()
    guard build.terminationStatus == 0 else { throw ServerServiceError.disconnected }
    executable = output
    return output
  }

  private static func isFixtureExecutableFresh(at output: URL, repo: URL) -> Bool {
    let fm = FileManager.default
    guard fm.isExecutableFile(atPath: output.path),
      let outputDate = try? output.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
    else { return false }
    let serverDir = repo.appendingPathComponent("TerminalServer", isDirectory: true)
    guard let enumerator = fm.enumerator(
      at: serverDir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
    else { return false }
    for case let url as URL in enumerator {
      let name = url.lastPathComponent
      guard name.hasSuffix(".go") || name == "go.mod" || name == "go.sum" else { continue }
      guard let mtime = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate, mtime <= outputDate
      else { return false }
    }
    let buildScript = repo.appendingPathComponent("scripts/build-terminal-server.sh")
    if let mtime = try? buildScript.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate, mtime > outputDate
    {
      return false
    }
    return true
  }

}
