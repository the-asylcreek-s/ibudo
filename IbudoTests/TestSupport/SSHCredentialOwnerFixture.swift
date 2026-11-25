import Foundation
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoStorage

/// Runs the Go owner against a disposable native schema. Closing the Swift database
/// after bootstrap leaves the RPC client as the only access path.
@MainActor
final class SSHCredentialOwnerFixture {
  private static var executable: URL?
  let root: URL
  let process: Process
  let service: ServerSSHCredentialService
  let profiles: ServerSSHService
  let activity: ServerActivityWriter

  init(_ bootstrap: DatabaseBootstrapResult, stateRoot: URL? = nil) async throws {
    let executable = try Self.fixtureExecutable()
    root =
      stateRoot
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("ic-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let socket = root.appendingPathComponent(String(UUID().uuidString.prefix(4))).path
    let process = Process()
    self.process = process
    process.executableURL = executable
    process.arguments = ["-test.run=^TestSSHCredentialFixtureProcess$"]
    var env = ProcessInfo.processInfo.environment
    env["IBUDO_CREDENTIAL_FIXTURE_SOCKET"] = socket
    process.environment = env
    try process.run()
    do {
      let client = ServerServiceClient(transport: UnixServerServiceTransport(socketPath: socket))
      let identity = try await Self.waitForOwner(client: client, process: process)
      let readiness = try bootstrap.publishServerReadiness(installationID: identity.serverID)
      let _: ServerServiceResult<Empty> = try await client.execute(
        method: "storage.bind", payload: readiness, identity: identity)
      service = ServerSSHCredentialService(client: client, owner: identity)
      profiles = ServerSSHService(client: client)
      activity = ServerActivityWriter(
        service: ServerActivityService(client: client, owner: identity),
        onFailure: { _ in })
    } catch {
      process.terminate()
      throw error
    }
  }

  deinit {
    if process.isRunning { process.terminate() }
  }

  func stop() {
    if process.isRunning {
      process.terminate()
      process.waitUntilExit()
    }
  }

  private static func waitForOwner(client: ServerServiceClient, process: Process) async throws
    -> ServerIdentity
  {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while process.isRunning && clock.now < deadline {
      if let hello = try? await client.handshake(),
        hello.info.directOwnerGUI == true
      {
        return hello.cursor.identity
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw ServerServiceError.disconnected
  }

  private static func fixtureExecutable() throws -> URL {
    if let executable { return executable }
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let output = repo.appendingPathComponent(".build/terminal-server/credential-owner-fixture")
    let build = Process()
    build.currentDirectoryURL = repo
    build.executableURL = repo.appendingPathComponent("scripts/build-terminal-server.sh")
    build.arguments = ["go", "test", "-c", "-o", output.path, "."]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin"
    build.environment = env
    try build.run()
    build.waitUntilExit()
    guard build.terminationStatus == 0 else { throw ServerServiceError.disconnected }
    executable = output
    return output
  }

  private struct Empty: Decodable {}
}
