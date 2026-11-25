import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoDebug

@MainActor
final class SSHCredentialProductionCompositionIntegrationTests: XCTestCase {
  func testHostedAppInstallsCredentialSaveRepairAndSharedProfileRuntimeComposition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bootstrap = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: root.appendingPathComponent("ibudo.sqlite"))
    ).bootstrap()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let launch = IbudoAppLaunch()
    launch.loadFixture(appDelegate: AppDelegate(), credentialService: owner.service)
    let installation = try XCTUnwrap(IbudoApp.sshCredentialProductionComposition)
    let draft = try SSHProfileEditableDraft(
      displayName: "Hosted composition",
      address: "hosted.example",
      username: "deploy")
    let request = SSHProfileEditorCredentialSaveRequest(
      operation: .create(draft: draft),
      credentials: try SSHCredentialCoordinationRequest(mutations: []))

    XCTAssertEqual(
      installation.saveAuthorizationBridge.begin(request: request, currentDraft: nil),
      .authorized(request))
    let repaired = await installation.startupRepairTask.value
    XCTAssertEqual(repaired.outcome, .saved)
    let configured = try await installation.runtime.configuredCredentials(profileID: UUID())
    XCTAssertEqual(configured, [:])
  }

  func testProductionCredentialDiagnosticsEmitOnlyAllowlistedRuntimeTraceFields() throws {
    let lines = SSHCredentialTraceLineRecorder()
    let recorder = RuntimeTraceRecorder(lineSink: lines.record)
    let sink = AppDiagnosticsBootstrap.sshCredentialDiagnosticsSink(
      runtimeTraceRecorder: recorder)

    sink([
      "operation": "save",
      "outcome": "failed",
      "duration_ms": "12",
      "purpose_count": "1",
      "cleanup_count": "0",
      "credential_id": "credential-identifier-sentinel",
      "profile_id": "profile-identifier-sentinel",
      "error": "raw-error-sentinel",
      "secret": "secret-sentinel",
    ])

    let line = try XCTUnwrap(lines.last)
    XCTAssertTrue(line.contains("ssh.credential.operation"))
    for value in ["save", "failed", "12", "1", "0"] {
      XCTAssertTrue(line.contains(value))
    }
    for forbidden in [
      "credential-identifier-sentinel", "profile-identifier-sentinel",
      "raw-error-sentinel", "secret-sentinel",
    ] {
      XCTAssertFalse(line.contains(forbidden))
    }
  }
}

private final class SSHCredentialTraceLineRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var last: String? {
    lock.withLock { lines.last }
  }

  func record(_ line: String) {
    lock.withLock { lines.append(line) }
  }
}
