import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoDebug

@MainActor
final class SSHCredentialProductionCompositionIntegrationTests: XCTestCase {
  func testHostedAppInstallsCredentialSaveRepairAndSharedProfileRuntimeComposition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "icp-\(UUID().uuidString.prefix(8))")
    let bootstrap = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: root.appendingPathComponent("server.sqlite"))
    ).bootstrap()
    let usage = CommandUsageStore(database: bootstrap.database)
    try usage.recordUse(actionID: ActionID("interop.viewer"))
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    defer { owner.stop() }
    try bootstrap.database.close()
    let importRoot = root.appendingPathComponent("import", isDirectory: true)
    try FileManager.default.createDirectory(at: importRoot, withIntermediateDirectories: true)
    let source = importRoot.appendingPathComponent("server.sqlite")
    try FileManager.default.copyItem(at: bootstrap.databaseURL, to: source)
    try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: source.path)
    let sourceBytes = try Data(contentsOf: source)
    let ownerClient = LocalServerService(socketPath: owner.socketPath).client
    let local = LocalServerService(
      socketPath: importRoot.appendingPathComponent("server/socket").path, client: ownerClient)
    let launch = IbudoAppLaunch(localServer: local)
    try await launch.loadWorkspace(appDelegate: AppDelegate())
    let clientURL = importRoot.appendingPathComponent(ClientDatabase.fileName)
    let clientDatabase = try AppDatabase.open(at: clientURL)
    defer { try? clientDatabase.close() }
    XCTAssertEqual(try CommandUsageStore(database: clientDatabase)
      .usageEntry(actionID: ActionID("interop.viewer"))?.useCount, 1)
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
