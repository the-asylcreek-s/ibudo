import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHSessionLauncherSwiftPMTests")
struct SSHSessionLauncherSwiftPMTests {
  @Test func missingLauncherFallsBackWithinBoundWithoutInheritedChannel() throws {
    let home = try temporaryHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let clock = try Self.installVirtualClock(in: home)
    let process = Process()
    let output = Pipe()
    let input = Pipe()
    configure(
      process, home: home, clock: clock, output: output,
      locator: String(repeating: "0", count: 32))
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
    #expect(try clock.elapsedSeconds() == 30)
    #expect(Date().timeIntervalSince(started) < 5)
  }

  // A lock left by a killed install never goes away, so it must not hold
  // every later session for the full 20 seconds.
  @Test func abandonedInstallLockDoesNotHoldTheSession() async throws {
    let fixture = try LauncherFixture(launcher: launcherScript(digest: oldDigest, label: "STALE"))
    defer { fixture.remove() }
    let lock = fixture.home.appending(path: ".ibudo/.shell-integration-bootstrap.lock")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: lock.path)
    let started = ContinuousClock.now
    try fixture.process.run()
    try await fixture.process.exit(within: 30)
    #expect(fixture.output().contains("STALE:\(fixture.locator)"))
    #expect(try fixture.clock.elapsedSeconds() == 3)
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  private let oldDigest = String(repeating: "a", count: 64)

  private func launcherScript(digest: String, label: String) -> String {
    "IBUDO_SESSION_BOOTSTRAP_VERSION=3\nreporter='/home/u/.ibudo/bin/ibudo-remote-\(digest)'\n"
      + "printf '\(label):%s\\n' \"$1\"\n"
  }

  private struct VirtualClock {
    let binDirectory: URL
    let clockFile: URL
    let initialSeconds = 1_000

    func elapsedSeconds() throws -> Int {
      let text = try String(contentsOf: clockFile, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (Int(text) ?? initialSeconds) - initialSeconds
    }
  }

  private static func installVirtualClock(in home: URL) throws -> VirtualClock {
    let bin = home.appending(path: "test-bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let clockFile = home.appending(path: "virtual-clock")
    try Data("1000\n".utf8).write(to: clockFile)
    let dateShim = bin.appending(path: "date")
    try Data("""
      #!/bin/sh
      if [ "$1" = "+%s" ]; then
        cat "$IBUDO_TEST_CLOCK_FILE"
      else
        exec /bin/date "$@"
      fi
      """.utf8).write(to: dateShim)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dateShim.path)
    let sleepShim = bin.appending(path: "sleep")
    try Data("""
      #!/bin/sh
      now=$(cat "$IBUDO_TEST_CLOCK_FILE")
      echo $((now + 1)) > "$IBUDO_TEST_CLOCK_FILE"
      """.utf8).write(to: sleepShim)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleepShim.path)
    return VirtualClock(binDirectory: bin, clockFile: clockFile)
  }

  private struct LauncherFixture {
    let home: URL
    let clock: VirtualClock
    let process = Process()
    let pipe = Pipe()
    let locator = "0123456789abcdef0123456789abcdef"

    init(launcher: String) throws {
      home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let integration = home.appending(path: ".ibudo/shell-integration")
      try FileManager.default.createDirectory(
        at: integration, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      clock = try SSHSessionLauncherSwiftPMTests.installVirtualClock(in: home)
      try install(launcher)
      let invocation = SSHSessionLauncher.invocation(
        SSHInvocation(executable: "/usr/bin/ssh", arguments: ["test-host"]), locator: locator,
        helperDigests: [String(repeating: "c", count: 64), String(repeating: "b", count: 64)])
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", invocation.arguments.last!]
      process.environment = [
        "HOME": home.path, "SHELL": "/bin/sh",
        "PATH": "\(clock.binDirectory.path):/usr/bin:/bin",
        "IBUDO_TEST_CLOCK_FILE": clock.clockFile.path,
      ]
      process.standardOutput = pipe
      process.standardError = pipe
    }

    func install(_ launcher: String) throws {
      let url = home.appending(path: ".ibudo/shell-integration/ibudo.session")
      try Data(launcher.utf8).write(to: url, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func output() -> String {
      String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }
  }

  private func temporaryHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
  }

  private func configure(
    _ process: Process, home: URL, clock: VirtualClock, output: Pipe, locator: String
  ) {
    let invocation = SSHSessionLauncher.invocation(
      SSHInvocation(executable: "/usr/bin/ssh", arguments: ["test-host"]), locator: locator
    )
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", invocation.arguments.last!]
    process.environment = [
      "HOME": home.path, "SHELL": "/bin/sh",
      "PATH": "\(clock.binDirectory.path):/usr/bin:/bin",
      "IBUDO_TEST_CLOCK_FILE": clock.clockFile.path,
      SSHRemoteCWDChannel.environmentName: "stale-private-channel",
    ]
    process.standardOutput = output
    process.standardError = output
  }
}
