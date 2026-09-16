import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite(.serialized)
struct SSHOwnedConnectionAuthenticationSwiftPMTests {
  @Test(
    .enabled(if: ProcessInfo.processInfo.environment["IBUDO_SSH_FIRST_AUTH_FIXTURE"] != nil),
    arguments: ["password", "cancel", "reject", "cancel_password", "hangup", "passphrase"])
  func realOpenSSHAuthenticatesOnceAndCleansUp(mode: String) throws {
    guard let descriptor = ProcessInfo.processInfo.environment["IBUDO_SSH_FIRST_AUTH_FIXTURE"] else {
      return
    }
    let fixture = try JSONDecoder().decode(
      Fixture.self, from: Data(contentsOf: URL(filePath: descriptor)))
    let home = URL(filePath: fixture.root).appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: home) }
    let knownHosts = home.appending(path: "known_hosts")
    try Data().write(to: knownHosts)
    let authentication = mode == "passphrase"
      ? ["-o", "PreferredAuthentications=publickey", "-o", "IdentitiesOnly=yes", "-i", fixture.identityFile]
      : ["-o", "PreferredAuthentications=password"]
    let username = mode == "passphrase" ? "fixture-key" : "fixture"
    let base = SSHInvocation(
      executable: "/usr/bin/ssh",
      arguments: [
        "-F", "/dev/null", "-o", "StrictHostKeyChecking=ask",
        "-o", "UserKnownHostsFile=\(knownHosts.path)", "-o", "GlobalKnownHostsFile=/dev/null",
        "-o", "NumberOfPasswordPrompts=1",
      ] + authentication + ["-p", String(fixture.port), "\(username)@127.0.0.1"])
    let owned = try SSHOwnedConnection(base: base)
    defer { owned.close() }
    let session = SSHInvocation(
      executable: base.executable, arguments: ["-tt"] + base.arguments + ["fixture-session"])
    let helper = SSHInvocation(
      executable: base.executable,
      arguments: owned.slaveArguments(["-o", "BatchMode=yes", "-T"] + base.arguments))
    let input = Input(
      invocation: owned.invocation(session: session), helper: helper,
      home: home.path, socket: owned.socketPath, directory: owned.directoryURL.path,
      counts: URL(filePath: fixture.root).appending(path: "counts.json").path, mode: mode)
    let repository = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    process.arguments = [repository.appending(path: "scripts/ssh-first-auth/client.py").path]
    let stdin = Pipe()
    let output = Pipe()
    process.standardInput = stdin
    process.standardOutput = output
    process.standardError = output
    try process.run()
    try stdin.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(input))
    try stdin.fileHandleForWriting.close()
    let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "\(result)")
    #expect(result.contains("PASS:"), "\(result)")
    #expect(!FileManager.default.fileExists(atPath: owned.directoryURL.path))
  }

  private struct Fixture: Decodable {
    let port: Int
    let root: String
    let identityFile: String
  }

  private struct Input: Encodable {
    let invocation: SSHInvocation
    let helper: SSHInvocation
    let home: String
    let socket: String
    let directory: String
    let counts: String
    let mode: String
  }
}
