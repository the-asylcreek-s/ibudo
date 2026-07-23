import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteHelperInstallPermissionsSwiftPMTests {
  @Test func uploadSetsPrivateUmaskBeforeCreatingNamespace() async throws {
    let fixture = try BundleFixture()
    let executor = RecordingBootstrapExecutor(probe: .incompatible)
    let coordinator = SSHRemoteHelperBootstrapCoordinator(
      bundleRootURL: fixture.root,
      executor: executor,
      randomHex: { String(repeating: "1", count: 32) }
    )

    _ = try await coordinator.start()

    let roles = await executor.roles
    let commands = await executor.commands
    let uploadIndex = try #require(roles.firstIndex(of: .upload))
    let uploadCommand = commands[uploadIndex]
    let umask = try #require(uploadCommand.range(of: "umask 077"))
    let directoryCreation = try #require(uploadCommand.range(of: "directory=$HOME"))
    #expect(umask.lowerBound < directoryCreation.lowerBound)
  }
}
