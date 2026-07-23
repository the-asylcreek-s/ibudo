import XCTest

@MainActor
final class SSHRemoteCWDOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CWD_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_REMOTE_CWD_ACCEPTANCE=1 to run isolated SSH remote-cwd acceptance."
    )
  }

  func testControlledOpenSSHProjectsBashAndZshRemoteCWD() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertBashAndZshProjection()
  }

  func testMissingHookUnsupportedShellAndRemoteCommandStayUsableAndUnavailable()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertUninstrumentedSessionsStayUsableAndUnavailable()
  }

  func testMissingAcceptEnvStaysUsableAndUnavailable() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture(acceptEnvironment: false)

    try await acceptance.assertMissingAcceptEnvStaysUsableAndUnavailable()
  }

  func testNineSameAccountPanesResolveOnlyTheirOwningHelper() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertNineSameAccountPanesRemainIsolated()
  }

  func testHelperDegradationClearsCWDWithoutBreakingInteractiveSSH() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertHelperDegradationKeepsInteractiveSSHUsable()
  }

  func testHelperReplacementClearsRejectsOldAuthorityAndRetriesUnchangedCWD()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertHelperReplacementRetriesUnchangedCWD()
  }

  func testInvalidCurrentClearsWhileStaleReplayAndUnauthenticatedCannotEraseNewerCWD()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertInvalidAndAdversarialReportOrdering()
  }

  func testReconnectIdentityReplacementTerminalEndAndPaneCloseRotateAuthority()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertReconnectIdentityEndAndCloseRotateAuthority()
  }

  func testReporterAdmissionStaysUnder50MillisecondsWhileAppProjectionIsDelayed()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertReporterAdmissionIsIndependentOfAppProjectionLatency()
  }

  func testActivationBeforeIngressWaitsForFirstLaterPromptWithoutPolling() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertActivationBeforeIngressRetriesAtLaterPrompt()
  }

  func testControlledTraceActivityTerminalAndRestoreEvidenceExcludeLivePrivateState()
    async throws
  {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertTraceActivityTerminalAndRestorePrivacy()
  }

  func testReporterTimeoutAfterAdmissionRetriesUnchangedCWDAtNextPrompt() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let acceptance = try fixture.makeRemoteCWDAcceptanceFixture()

    try await acceptance.assertReporterTimeoutAfterAdmissionRetriesUnchangedCWD()
  }
}
