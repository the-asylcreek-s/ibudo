import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteIntegrationReuseSwiftPMTests {
  @Test(arguments: [true, false])
  func onlyProfilesSkipVerifiedIntegration(_ enabled: Bool) async throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
    let expected = SSHRemoteHelperExpectation(
      selection: try catalog.select(platform: .linuxAMD64).selection)
    let response =
      Data("Linux\0x86_64\0/home/test\0".utf8) + expected.reuseOutput + Data("\01\0".utf8)
    let executor = RecordingBootstrapExecutor(rawProbe: response)
    let events = LockedDiagnosticEvents()
    _ = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: executor, allowVerifiedIntegrationReuse: enabled,
      diagnosticHandler: events.append
    ).start()
    let integrationEvents = events.values.filter { $0.operation == .installShellIntegration }
    #expect(integrationEvents.map(\.result) == (enabled ? [.reused] : [.started, .succeeded]))
    #expect(integrationEvents.first?.durationMilliseconds == nil)
    #expect(
      await executor.roles
        == (enabled
          ? [.probe, .primary, .filesystem] : [.probe, .bootstrap, .primary, .filesystem]))
  }

  @Test(arguments: [true, false])
  func failedRepairStillStartsBothTransports(_ throwsError: Bool) async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(
      probe: .compatible(fixture.selfCheck), failingRole: throwsError ? .bootstrap : nil,
      unexpectedOutputRole: throwsError ? nil : .bootstrap)
    let events = LockedDiagnosticEvents()
    _ = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: executor, allowVerifiedIntegrationReuse: true,
      diagnosticHandler: events.append
    ).start()
    #expect(await executor.roles == [.probe, .bootstrap, .primary, .filesystem])
    let integrationEvents = events.values.filter { $0.operation == .installShellIntegration }
    #expect(integrationEvents.map(\.result) == [.started, .failed])
    #expect(integrationEvents.last?.diagnostic == .preHandshakeUnavailable)
    #expect(integrationEvents.last?.durationMilliseconds != nil)
  }

  @Test(arguments: [false, true])
  func oldResponseOrIncompatibleHelperStillInstalls(_ incompatible: Bool) async throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
    let expected = SSHRemoteHelperExpectation(
      selection: try catalog.select(platform: .linuxAMD64).selection)
    let check = incompatible ? Data() : expected.reuseOutput
    let suffix = incompatible ? Data("\01\0".utf8) : Data([0])
    let executor = RecordingBootstrapExecutor(
      rawProbe: Data("Linux\0x86_64\0/home/test\0".utf8) + check + suffix)
    _ = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root, executor: executor, allowVerifiedIntegrationReuse: true
    ).start()
    #expect(await executor.roles.contains(.bootstrap))
    #expect(await executor.roles.contains(.upload) == incompatible)
  }

  @Test(arguments: ["", "0", "yes", "1\0extra"])
  func malformedOrNegativeReadinessCannotSkipInstallation(_ flag: String) async throws {
    let fixture = try BundleFixture()
    let catalog = try SSHRemoteHelperBundleLocator(rootURL: fixture.root).load()
    let expected = SSHRemoteHelperExpectation(
      selection: try catalog.select(platform: .linuxAMD64).selection)
    let response =
      Data("Linux\0x86_64\0/home/test\0".utf8) + expected.reuseOutput
      + Data(("\0" + flag + "\0").utf8)
    let executor = RecordingBootstrapExecutor(rawProbe: response)
    do {
      _ = try await SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: fixture.root, executor: executor, allowVerifiedIntegrationReuse: true
      ).start()
      #expect(flag == "0")
      #expect(await executor.roles.contains(.bootstrap))
    } catch {
      #expect(flag != "0")
      #expect(await executor.roles == [.probe])
    }
  }
}

@Suite struct SSHRemoteIntegrationProbeProcessSwiftPMTests {
  @Test(arguments: ["ibudo.bash", "ibudo.zsh", "ibudo.session"])
  func missingAndAlteredHooksAreRepaired(_ name: String) async throws {
    let fixture = try IntegrationProbeFixture()
    #expect(try await fixture.ready() == false)
    try await fixture.install()
    #expect(try await fixture.ready())
    let target = fixture.integration.appending(path: name)
    let original = try Data(contentsOf: target)
    try Data(original.dropLast()).write(to: target)
    #expect(try await fixture.ready() == false)
    try await fixture.install()
    #expect(try await fixture.ready())
    try FileManager.default.removeItem(at: target)
    #expect(try await fixture.ready() == false)
    try await fixture.install()
    #expect(try await fixture.ready())
  }

  @Test(arguments: [
    "mode", "owner", "symlink", "directory", "lock", "reporter", "renderFailure", "nul", "ancestor",
    "reporterMode", "reporterCheck",
  ])
  func unsafeOrUnverifiableInstallationNeverClaimsReady(_ damage: String) async throws {
    let fixture = try IntegrationProbeFixture()
    try await fixture.install()
    #expect(try await fixture.ready())
    let target = fixture.integration.appending(path: "ibudo.session")
    switch damage {
    case "nul":
      var bytes = try Data(contentsOf: target)
      bytes.insert(0, at: 0)
      try bytes.write(to: target)
    case "mode":
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
    case "ancestor":
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: fixture.home.appending(path: ".ibudo/bin").path)
    case "reporterMode":
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o777], ofItemAtPath: fixture.reporter.path)
    case "reporterCheck":
      let source = try String(contentsOf: fixture.reporter, encoding: .utf8)
      try Data(
        source.replacingOccurrences(of: fixture.expected.canonicalSelfCheck, with: "{}").utf8
      )
      .write(to: fixture.reporter)
    case "owner":
      try fixture.writeTool("id", script: "#!/bin/sh\nprintf '%s\\n' 999999\n")
    case "symlink":
      let moved = fixture.home.appending(path: "saved-hook")
      try FileManager.default.moveItem(at: target, to: moved)
      try FileManager.default.createSymbolicLink(at: target, withDestinationURL: moved)
    case "directory":
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: fixture.integration.path)
    case "lock":
      try FileManager.default.createSymbolicLink(
        at: fixture.home.appending(path: ".ibudo/.shell-integration-bootstrap.lock"),
        withDestinationURL: fixture.home.appending(path: "absent"))
    case "reporter":
      try FileManager.default.removeItem(at: fixture.reporter)
      try FileManager.default.createSymbolicLink(
        at: fixture.reporter, withDestinationURL: fixture.installed)
    default:
      try fixture.writeHelper(at: fixture.reporter, renderExit: 1)
    }
    #expect(try await fixture.ready() == false)
  }
}

private final class IntegrationProbeFixture: @unchecked Sendable {
  let bundle: BundleFixture
  let catalog: SSHRemoteHelperVerifiedCatalog
  let selection: SSHRemoteHelperSelection
  let expected: SSHRemoteHelperExpectation
  let home: URL
  let installed: URL
  let reporter: URL
  let integration: URL
  let tools: URL

  init() throws {
    bundle = try BundleFixture()
    catalog = try SSHRemoteHelperBundleLocator(rootURL: bundle.root).load()
    selection = try catalog.select(platform: .linuxAMD64).selection
    expected = SSHRemoteHelperExpectation(selection: selection)
    home = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: ".build/integration-probe-\(UUID().uuidString)")
    let directory = home.appending(
      path: ".ibudo/bin/ibudo-remote/\(selection.appVersion)/linux-amd64")
    installed = directory.appending(path: "ibudo-remote")
    reporter = directory.appending(path: "ibudo-remote-\(selection.sha256)")
    integration = home.appending(path: ".ibudo/shell-integration")
    tools = home.appending(path: "tools")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    try writeHelper(at: installed)
    try writeTool(
      "uname", script: "#!/bin/sh\ncase \"$1\" in -s) echo Linux;; -m) echo x86_64;; esac\n")
  }

  deinit { try? FileManager.default.removeItem(at: home) }

  func writeTool(_ name: String, script: String) throws {
    let target = tools.appending(path: name)
    try Data(script.utf8).write(to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
  }

  func writeHelper(at path: URL, renderExit: Int = 0) throws {
    let script = """
      #!/bin/sh
      case "$1" in
        self-check) printf '%s\\n' '\(expected.canonicalSelfCheck)' ;;
        internal-render-shell-integration) printf 'hook:%s\\n\\n' "$0"; exit \(renderExit) ;;
        *) exit 1 ;;
      esac
      """
    try Data(script.utf8).write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
  }

  func install() async throws {
    let request = try SSHRemoteShellIntegrationBootstrap.request(
      selection: selection, canonicalSelfCheck: expected.canonicalSelfCheck,
      nonce: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
    #expect(try await run(request.remoteCommand).status == 0)
  }

  func ready() async throws -> Bool {
    let command = try SSHRemoteHelperProbe.command(catalog: catalog, checkIntegration: true)
    let result = try await run(command.text)
    #expect(result.status == 0)
    return try SSHRemoteHelperProbe.decode(result.output).integrationReady
  }

  func run(_ command: String) async throws -> (status: Int32, output: Data) {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        do {
          let process = Process()
          process.executableURL = URL(fileURLWithPath: "/bin/sh")
          process.arguments = ["-c", command]
          process.environment = ["HOME": self.home.path, "PATH": "\(self.tools.path):/usr/bin:/bin"]
          let output = Pipe()
          process.standardOutput = output
          process.standardError = FileHandle.nullDevice
          try process.run()
          let data = output.fileHandleForReading.readDataToEndOfFile()
          process.waitUntilExit()
          continuation.resume(returning: (process.terminationStatus, data))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }
}
