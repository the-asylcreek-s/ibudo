import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoDebug
@testable import IbudoTerminalRuntime

@MainActor
final class SSHCredentialProductionCompositionIntegrationTests: XCTestCase {
  func testHostedAppInstallsCredentialSaveRepairAndSharedProfileRuntimeComposition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "icp-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: root) }
    let bootstrap = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: root.appendingPathComponent("server.sqlite"))
    ).bootstrap()
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let viewerRoot = root.appendingPathComponent("viewer", isDirectory: true)
    try FileManager.default.createDirectory(at: viewerRoot, withIntermediateDirectories: true)
    let source = viewerRoot.appendingPathComponent("server.sqlite")
    try FileManager.default.copyItem(at: bootstrap.databaseURL, to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: source.path)
    let sourceBytes = try Data(contentsOf: source)
    let ownerClient = LocalServerService(socketPath: owner.socketPath).client
    // Calls go to the owner fixture. A real start would leave a detached server running after the
    // test, because the session stream keeps starting one while the viewer socket is absent.
    let local = LocalServerService(
      socketPath: viewerRoot.appendingPathComponent("server/socket").path, client: ownerClient,
      start: { ("viewer-fixture", false) })
    let launch = IbudoAppLaunch(localServer: local)
    try await launch.loadWorkspace(appDelegate: AppDelegate())
    let clientURL = viewerRoot.appendingPathComponent(ClientDatabase.fileName)
    let clientDatabase = try AppDatabase.open(at: clientURL)
    defer { try? clientDatabase.close() }
    XCTAssertTrue(try clientDatabase.tableExists("command_usage"))
    XCTAssertFalse(try clientDatabase.tableExists("ssh_credentials"))
    XCTAssertEqual(try Data(contentsOf: source), sourceBytes)
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path)[.posixPermissions]
      as? Int, 0o400)
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: root.appendingPathComponent("server.sqlite.readiness.json").path))
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: owner.root.appendingPathComponent("storage-binding.json").path))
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
