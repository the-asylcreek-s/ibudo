import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHSessionLauncherSwiftPMTests")
struct SSHSessionLauncherSwiftPMTests {
  @Test(arguments: [false, true])
  func lateInstalledLauncherRunsPreparedLocator(replacesOldVersion: Bool) async throws {
    let home = try temporaryHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let process = Process()
    let output = Pipe()
    let locator = "0123456789abcdef0123456789abcdef"
    configure(process, home: home, output: output, locator: locator)
    let integration = home.appending(path: ".ibudo/shell-integration")
    try FileManager.default.createDirectory(
      at: integration, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let launcher = integration.appending(path: "ibudo.session")
    if replacesOldVersion {
      try Data("IBUDO_SESSION_BOOTSTRAP_VERSION=2\nprintf 'STALE_LAUNCHER\\n'\n".utf8).write(to: launcher)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: launcher.path)
    }
    try process.run()
    try await Task.sleep(for: .seconds(12))
    try Data(
      "IBUDO_SESSION_BOOTSTRAP_VERSION=3\nprintf 'LAUNCHER:%s\\nREMAINING:%s\\n' \"$1\" \"$(($2 - $(date +%s)))\"\n"
        .utf8
    )
    .write(to: launcher)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: launcher.path)
    try await process.exit(within: 30)
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(process.terminationStatus == 0)
    #expect(!text.contains("STALE_LAUNCHER"))
    #expect(text.contains("LAUNCHER:\(locator)"))
    let remainingLine = try #require(
      text.split(separator: "\n").first { $0.hasPrefix("REMAINING:") })
    let remaining = try #require(Int(remainingLine.dropFirst("REMAINING:".count)))
    #expect(remaining > 0 && remaining <= 18)
  }

  @Test func missingLauncherFallsBackWithinBoundWithoutInheritedChannel() throws {
    let home = try temporaryHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let process = Process()
    let output = Pipe()
    let input = Pipe()
    configure(process, home: home, output: output, locator: String(repeating: "0", count: 32))
    process.standardInput = input
    let started = Date()
    try process.run()
    input.fileHandleForWriting.write(Data("printf 'FALLBACK_READY\\n'; env; exit\n".utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(process.terminationStatus == 0)
    #expect(text.contains("FALLBACK_READY"))
    #expect(!text.contains("stale-private-channel"))
    #expect(Date().timeIntervalSince(started) < 35)
  }

  private func temporaryHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
  }

  private func configure(_ process: Process, home: URL, output: Pipe, locator: String) {
    let invocation = SSHSessionLauncher.invocation(
      SSHInvocation(executable: "/usr/bin/ssh", arguments: ["test-host"]), locator: locator
    )
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", invocation.arguments.last!]
    process.environment = [
      "HOME": home.path, "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin",
      SSHRemoteCWDChannel.environmentName: "stale-private-channel",
    ]
    process.standardOutput = output
    process.standardError = output
  }
}
