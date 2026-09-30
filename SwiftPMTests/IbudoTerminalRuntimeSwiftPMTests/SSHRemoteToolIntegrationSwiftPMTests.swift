import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteToolIntegrationSwiftPMTests {
  @Test func productionHelperInstallsAndReusesBundledPlugins() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let home = root.appending(path: ".build/tool-install-home-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let events = LockedDiagnosticEvents()
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: root.appending(path: "Ibudo/remote-helpers"),
      executor: LocalBootstrapExecutor(home: home), diagnosticHandler: events.append)
    for expectedResult in [SSHRemoteCapabilityDiagnosticResult.succeeded, .reused] {
      _ = try await coordinator.start()
      #expect(events.values.last { $0.operation == .installToolIntegrations }?.result == expectedResult)
      for integration in LocalToolIntegration.allCases {
        let source = try LocalToolIntegrationTreeSnapshot(
          rootURL: root.appending(path: "Ibudo/tool-integrations/\(integration.rawValue)"))
        let installed = try LocalToolIntegrationTreeSnapshot(
          rootURL: home.appending(path: ".ibudo/integrations/\(integration.rawValue)"))
        #expect(source == installed)
      }
    }
  }

  @Test func payloadPreservesCanonicalNamesContentsAndExecutableBits() throws {
    let fixture = try ToolBundleFixture()
    let request = try SSHRemoteToolIntegrationBootstrap.request(
      selection: fixture.selection, bundledRootURL: fixture.plugins)
    let payload = try JSONDecoder().decode(
      SSHRemoteToolIntegrationBootstrap.Payload.self, from: #require(request.stdin))
    #expect(payload.plugins.map(\.name) == ["ibudo.nvim", "ibudo-tmux"])
    #expect(payload.plugins[0].files[0].path == "lua/ibudo/init.lua")
    #expect(payload.plugins[0].files[0].contents == Data("return {}\n".utf8))
    #expect(!payload.plugins[0].files[0].executable)
    #expect(payload.plugins[1].files[0].path == "scripts/report.sh")
    #expect(payload.plugins[1].files[0].executable)
    #expect(request.role == .bootstrap)
    #expect(request.remoteCommand.contains("internal-install-tool-integrations"))
    #expect(!request.remoteCommand.contains("/dev/"))
  }

  @Test(arguments: [false, true])
  func requestInvokesHelperWithPayloadAndRejectsSymlink(_ symlink: Bool) throws {
    let fixture = try ToolBundleFixture()
    let directory = fixture.root.appending(path: ".ibudo/bin/ibudo-remote/1.0/linux-amd64")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let helper = directory.appending(path: "ibudo-remote")
    try Data("#!/bin/sh\n[ \"$1\" = internal-install-tool-integrations ] || exit 2\ncat\n".utf8)
      .write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
    if symlink {
      let target = fixture.root.appending(path: "helper")
      try FileManager.default.moveItem(at: helper, to: target)
      try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: target)
    }
    let request = try SSHRemoteToolIntegrationBootstrap.request(
      selection: fixture.selection, bundledRootURL: fixture.plugins)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", request.remoteCommand]
    process.environment = ["HOME": fixture.root.path, "PATH": "/usr/bin:/bin"]
    let payloadFile = fixture.root.appending(path: "payload.json")
    try #require(request.stdin).write(to: payloadFile)
    let input = try FileHandle(forReadingFrom: payloadFile)
    defer { try? input.close() }
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    let received = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == (symlink ? 1 : 0))
    #expect(received == (symlink ? Data() : request.stdin))
  }

  @Test(arguments: ["missing", "symlink", "empty", "oversized"])
  func invalidBundleFailsBeforeUpload(_ fault: String) async throws {
    let fixture = try ToolBundleFixture()
    let nvim = fixture.plugins.appending(path: "ibudo.nvim")
    let source = nvim.appending(path: "lua/ibudo/init.lua")
    if fault == "oversized" {
      try Data(repeating: 0, count: 2 * 1024 * 1024 + 1).write(to: source)
    } else {
      try FileManager.default.removeItem(at: nvim)
      if fault == "symlink" {
        try FileManager.default.createSymbolicLink(
          at: nvim, withDestinationURL: fixture.plugins.appending(path: "ibudo-tmux"))
      } else if fault == "empty" {
        try FileManager.default.createDirectory(at: nvim, withIntermediateDirectories: true)
      }
    }
    let executor = ToolBootstrapExecutor(base: RecordingBootstrapExecutor(probe: .incompatible))
    let events = LockedDiagnosticEvents()
    _ = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.helperRoot, executor: executor, diagnosticHandler: events.append
    ).start()
    #expect(await executor.requests.isEmpty)
    #expect(await executor.base.roles.suffix(2) == [.primary, .filesystem])
    let failure = try #require(events.values.last { $0.operation == .installToolIntegrations })
    #expect(failure.result == .failed)
    #expect(failure.diagnostic == .invalidLocalManifest)
  }

  @Test(arguments: [false, true], ["installed\n", "unchanged\n", "unexpected", "throw"])
  func everyBootstrapInstallsBeforeTransportsAndFailureIsBestEffort(
    warm: Bool, response: String
  ) async throws {
    let fixture = try ToolBundleFixture()
    let expected = SSHRemoteHelperExpectation(selection: fixture.selection)
    let base = RecordingBootstrapExecutor(
      rawProbe: Data("Linux\0x86_64\0/home/test\0".utf8)
        + (warm ? expected.reuseOutput : Data()) + Data("\01\0".utf8))
    let executor = ToolBootstrapExecutor(base: base, response: response)
    let events = LockedDiagnosticEvents()
    let result = try await SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.helperRoot, executor: executor, allowVerifiedIntegrationReuse: true,
      diagnosticHandler: events.append
    ).start()
    #expect(await executor.requests.count == 1)
    #expect(await executor.rolesAtUpload == (warm ? [.probe] : [.probe, .upload, .bootstrap, .bootstrap]))
    #expect(await base.roles.suffix(2) == [.primary, .filesystem])
    #expect(!(result.primary as! TestStreamingHandle).wasCancelled)
    let toolEvents = events.values.filter { $0.operation == .installToolIntegrations }
    #expect(toolEvents.map(\.result) == [.started,
      response == "installed\n" ? .succeeded : response == "unchanged\n" ? .reused : .failed])
    #expect(toolEvents.last?.durationMilliseconds != nil)
    #expect(events.values.contains { $0.operation == .installShellIntegration && $0.result == (warm ? .reused : .succeeded) })
  }
}

private final class ToolBundleFixture {
  let source: BundleFixture
  let root: URL
  let helperRoot: URL
  let plugins: URL
  let selection: SSHRemoteHelperSelection

  init() throws {
    source = try BundleFixture()
    root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: ".build/tool-bootstrap-\(UUID().uuidString)")
    helperRoot = root.appending(path: "remote-helpers")
    plugins = root.appending(path: "tool-integrations")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: source.root, to: helperRoot)
    selection = try SSHRemoteHelperBundleLocator(rootURL: helperRoot).load()
      .select(platform: .linuxAMD64).selection
    for (path, contents, mode) in [
      ("ibudo.nvim/lua/ibudo/init.lua", "return {}\n", 0o644),
      ("ibudo-tmux/scripts/report.sh", "#!/bin/sh\n", 0o755),
    ] {
      let target = plugins.appending(path: path)
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(contents.utf8).write(to: target)
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
    }
  }

  deinit { try? FileManager.default.removeItem(at: root) }
}

private actor ToolBootstrapExecutor: SSHRemoteHelperProcessExecuting {
  let base: RecordingBootstrapExecutor
  let response: String
  private(set) var requests: [SSHRemoteHelperProcessRequest] = []
  private(set) var rolesAtUpload: [SSHCapabilityProcessRole] = []

  init(base: RecordingBootstrapExecutor, response: String = "installed\n") {
    self.base = base
    self.response = response
  }

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    guard request.remoteCommand.contains("internal-install-tool-integrations") else {
      return try await base.run(request)
    }
    requests.append(request)
    rolesAtUpload = await base.roles
    if response == "throw" { throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable }
    return SSHRemoteHelperProcessOutput(stdout: Data(response.utf8))
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    try await base.start(request)
  }
}
