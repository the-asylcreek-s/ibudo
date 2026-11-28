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
      try Data("IBUDO_SESSION_BOOTSTRAP_VERSION=2\nprintf 'STALE_LAUNCHER\\n'\n".utf8).write(
        to: launcher)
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

  // A helper update rewrites ibudo.session a moment after the session starts;
  // the previous version-3 launcher must not win that race.
  @Test func staleLauncherWaitsForTheBundledHelper() async throws {
    let fixture = try LauncherFixture(launcher: launcherScript(digest: oldDigest, label: "STALE"))
    defer { fixture.remove() }
    let upload = fixture.home.appending(
      path: ".ibudo/bin/ibudo-remote/1.0/linux-amd64/ibudo-upload-1")
    try FileManager.default.createDirectory(
      at: upload.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: upload)
    try fixture.process.run()
    try await Task.sleep(for: .seconds(5))
    try FileManager.default.removeItem(at: upload)
    try fixture.install(launcherScript(digest: newDigest, label: "CURRENT"))
    try await fixture.process.exit(within: 30)
    let text = fixture.output()
    #expect(!text.contains("STALE"))
    #expect(text.contains("CURRENT:\(fixture.locator)"))
  }

  @Test func currentLauncherStartsWithoutWaiting() async throws {
    let fixture = try LauncherFixture(launcher: launcherScript(digest: newDigest, label: "CURRENT"))
    defer { fixture.remove() }
    let started = ContinuousClock.now
    try fixture.process.run()
    try await fixture.process.exit(within: 30)
    #expect(fixture.output().contains("CURRENT:\(fixture.locator)"))
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  // A failed or absent install keeps the previous integration, without
  // making every session wait for an update that is not coming.
  @Test func staleLauncherRunsSoonWhenNoInstallIsVisible() async throws {
    let fixture = try LauncherFixture(launcher: launcherScript(digest: oldDigest, label: "STALE"))
    defer { fixture.remove() }
    let started = ContinuousClock.now
    try fixture.process.run()
    try await fixture.process.exit(within: 30)
    let elapsed = ContinuousClock.now - started
    #expect(fixture.output().contains("STALE:\(fixture.locator)"))
    #expect(elapsed >= .seconds(2) && elapsed < .seconds(5))
  }

  // The shell-integration bootstrap holds its lock while it installs the new
  // launcher, which can finish after the 3 second idle allowance.
  @Test func visibleInstallLockKeepsWaitingForTheBundledHelper() async throws {
    let fixture = try LauncherFixture(launcher: launcherScript(digest: oldDigest, label: "STALE"))
    defer { fixture.remove() }
    let lock = fixture.home.appending(path: ".ibudo/.shell-integration-bootstrap.lock")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    try fixture.process.run()
    try await Task.sleep(for: .seconds(5))
    try fixture.install(launcherScript(digest: newDigest, label: "CURRENT"))
    try FileManager.default.removeItem(at: lock)
    try await fixture.process.exit(within: 30)
    let text = fixture.output()
    #expect(!text.contains("STALE"))
    #expect(text.contains("CURRENT:\(fixture.locator)"))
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
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func coordinatorOffersEveryBundledHelperDigest() throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
    let digests = SSHRemoteCapabilityRuntimeCoordinator(bundleRootURL: fixture.root)
      .bundledHelperDigests
    #expect(!digests.isEmpty)
    #expect(Set(digests) == Set(catalog.manifest.artifacts.map(\.sha256)))
  }

  private let oldDigest = String(repeating: "a", count: 64)
  private let newDigest = String(repeating: "b", count: 64)

  private func launcherScript(digest: String, label: String) -> String {
    "IBUDO_SESSION_BOOTSTRAP_VERSION=3\nreporter='/home/u/.ibudo/bin/ibudo-remote-\(digest)'\n"
      + "printf '\(label):%s\\n' \"$1\"\n"
  }

  private struct LauncherFixture {
    let home: URL
    let process = Process()
    let pipe = Pipe()
    let locator = "0123456789abcdef0123456789abcdef"

    init(launcher: String) throws {
      home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let integration = home.appending(path: ".ibudo/shell-integration")
      try FileManager.default.createDirectory(
        at: integration, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try install(launcher)
      let invocation = SSHSessionLauncher.invocation(
        SSHInvocation(executable: "/usr/bin/ssh", arguments: ["test-host"]), locator: locator,
        helperDigests: [String(repeating: "c", count: 64), String(repeating: "b", count: 64)])
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", invocation.arguments.last!]
      process.environment = ["HOME": home.path, "SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"]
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
