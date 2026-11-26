import AppKit
import Foundation
import GRDB
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug
@testable import IbudoStorage

@MainActor
final class SSHSecretInsertionPrivacyAcceptanceTests: XCTestCase {
  func testProductionDiagnosticSerializationContainsOnlyStrictAllowlist() throws {
    let traceURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh-secret-insertion-diagnostic-\(UUID().uuidString).ndjson")
    defer { try? FileManager.default.removeItem(at: traceURL) }
    let writer = RuntimeTraceFileWriter(traceURL: traceURL)
    let sink = AppDiagnosticsBootstrap.sshSecretInsertionDiagnosticsSink(writer: writer)

    try sink([
      "operation_family": "ssh_secret_insertion",
      "outcome": "delivery_failed",
      "duration_bucket": "under_one_second",
      "delivery_may_be_partial": "true",
      "prohibited_extra": "must-not-serialize",
    ])
    writer.flushForTesting()

    let line = try XCTUnwrap(
      String(contentsOf: traceURL, encoding: .utf8)
        .split(separator: "\n").first.map(String.init))
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    XCTAssertEqual(
      object,
      [
        "operation_family": "ssh_secret_insertion",
        "outcome": "delivery_failed",
        "duration_bucket": "under_one_second",
        "delivery_may_be_partial": "true",
      ])
    XCTAssertFalse(line.contains("traceId"))
    XCTAssertFalse(line.contains("spanId"))
    XCTAssertFalse(line.contains("startedAt"))
    XCTAssertFalse(line.contains("durationMs"))
    XCTAssertFalse(line.contains("status"))
    XCTAssertFalse(line.contains("events"))
    XCTAssertFalse(line.contains("prohibited_extra"))
  }

  func testAllOutcomesEmitOnlyDedicatedBoundedDiagnosticsAndAccessibilityCopy() async {
    let cases: [(Result<Data, SSHCredentialKeychainError>, SSHSecretInsertionDeliveryResult)] = [
      (.success(Self.secret), .delivered),
      (.success(Data()), .delivered),
      (.failure(.cancelled), .delivered),
      (.failure(.authenticationDenied), .delivered),
      (.failure(.itemMissing), .delivered),
      (.failure(.lockedOrUnavailable), .delivered),
      (.success(Self.secret), .unavailable),
      (.success(Self.secret), .failedBeforeDelivery),
      (.success(Self.secret), .failedMayBePartial),
    ]

    for (retrieval, delivery) in cases {
      let diagnostics = SSHSecretInsertionPrivacyDiagnosticCollector()
      let coordinator = SSHSecretInsertionCoordinator(
        retrieve: { _ in retrieval },
        scheduler: .immediate,
        diagnostics: diagnostics.record)
      let result = await coordinator.insertResult(target: Self.target) { _, _ in delivery }
      let feedback =
        SSHSecretInsertionFeedback.message(
          for: SSHSecretInsertionFeedback.actionResult(
            result,
            actionID: SSHSecretInsertionActionID.loginPassword)) ?? ""

      XCTAssertFalse(Self.containsSentinel(feedback))
      XCTAssertEqual(diagnostics.values.count, 1)
      XCTAssertFalse(Self.containsSentinel(String(describing: diagnostics.values)))
      XCTAssertEqual(
        Set(diagnostics.values[0].keys),
        result.outcome == .deliveryFailed
          ? ["operation_family", "outcome", "duration_bucket", "delivery_may_be_partial"]
          : ["operation_family", "outcome", "duration_bucket"])
    }
  }

  func testProductionRuntimeAndFileBackedSurfacesContainNoProhibitedValues() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh-secret-insertion-privacy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock {
      try FileManager.default.removeItem(at: root)
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    let credentialID = SSHCredentialID(
      UUID(uuidString: "c275bbec-df74-474c-859a-598be591edf0")!)
    let diagnostics = SSHSecretInsertionPrivacyDiagnosticCollector()
    let lifecycle = InMemoryLifecycleRecorder()
    let adapter = SSHSecretInsertionEvidenceTerminalRuntimeAdapter()
    let secret = Self.secret
    let fixture = try await SSHSecretInsertionEvidenceRuntimeFixture(
      root: root,
      adapter: adapter,
      credentialID: credentialID,
      retrieve: { id in
        [
          credentialID,
          SSHCredentialID(
            UUID(uuidString: "ee964163-aae8-4892-9561-8b7a2a71637b")!),
        ].contains(id)
          ? .success(secret)
          : .failure(.itemMissing)
      },
      diagnostics: diagnostics.record,
      recorder: lifecycle)
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in
      await fixture.close(retaining: window)
    }
    let paneID = try await fixture.connectProfile()
    try await fixture.attachAndFocus(paneID: paneID, window: window)
    let actions = [
      (SSHSecretInsertionActionID.loginPassword, "Insert SSH Login Password"),
      (SSHSecretInsertionActionID.privateKeyPassphrase, "Insert SSH Key Passphrase"),
      (
        SSHSecretInsertionActionID.administratorPassword,
        "Insert SSH Administrator Password"
      ),
    ]
    let invocations = [
      (SSHSecretInsertionActionID.loginPassword, SSHSecretDeliveryResult.delivered),
      (SSHSecretInsertionActionID.privateKeyPassphrase, SSHSecretDeliveryResult.delivered),
      (SSHSecretInsertionActionID.administratorPassword, SSHSecretDeliveryResult.delivered),
      (SSHSecretInsertionActionID.loginPassword, SSHSecretDeliveryResult.failedMayBePartial),
    ]
    let exactIDs = actions.map(\.0)
    let insertionContext = fixture.runtime.currentActionContext(focusedWindowID: "main-window")
    XCTAssertEqual(insertionContext.selectedOrCurrentPane?.kind, .sshTerminal)
    XCTAssertEqual(insertionContext.keyboardOwnerPane?.id, paneID)
    for actionID in exactIDs {
      XCTAssertEqual(
        fixture.runtime.actionDispatcher.availability(
          ActionRequest(id: actionID),
          context: insertionContext),
        .available)
    }
    let pasteboard = NSPasteboard(name: .init("ssh-secret-insertion-privacy-\(UUID().uuidString)"))
    pasteboard.clearContents()
    let pasteboardChangeCount = pasteboard.changeCount
    var insertionSurfaces: [(name: String, value: String)] = []

    for (actionID, deliveryResult) in invocations {
      adapter.deliveryResult = deliveryResult
      fixture.runtime.commandPaletteController.open(
        context: insertionContext)
      XCTAssertEqual(fixture.runtime.commandPaletteController.openedCapturedOwner, .terminal)
      XCTAssertEqual(
        fixture.runtime.actionDispatcher.availability(
          ActionRequest(id: actionID),
          context: insertionContext),
        .available)
      fixture.runtime.commandPaletteController.updateQuery("Insert SSH")
      await fixture.runtime.commandPaletteController.waitForPendingSearchForTesting()
      let matchingIndexes = fixture.runtime.commandPaletteController.flatRows.indices.filter {
        fixture.runtime.commandPaletteController.flatRows[$0].primaryAction.actionID == actionID
      }
      XCTAssertEqual(matchingIndexes.count, 1)
      fixture.runtime.commandPaletteController.moveSelection(try XCTUnwrap(matchingIndexes.first))
      try await Task.sleep(for: .milliseconds(50))
      fixture.flushTrace()
      let baselineTrace = (try? Data(contentsOf: fixture.traceURL)) ?? Data()
      let baselineLifecycleCount = lifecycle.events.count
      let baselineActivityRows = try Self.activityRows(in: fixture.database)
      fixture.runtime.commandPaletteController.runSelected()
      await fixture.runtime.commandPaletteController.waitForPendingDispatchForTesting()
      fixture.flushTrace()
      let currentTrace = try Data(contentsOf: fixture.traceURL)
      XCTAssertTrue(currentTrace.starts(with: baselineTrace))
      insertionSurfaces.append(contentsOf: [
        (
          "runtime trace",
          String(
            decoding: currentTrace.dropFirst(baselineTrace.count), as: UTF8.self)
        ),
        (
          "lifecycle",
          String(
            describing: Array(lifecycle.events.dropFirst(baselineLifecycleCount)))
        ),
        (
          "activity",
          String(
            describing: Array(
              try Self.activityRows(in: fixture.database).dropFirst(baselineActivityRows.count)))
        ),
      ])
      if deliveryResult == .failedMayBePartial {
        XCTAssertTrue(fixture.runtime.commandPaletteController.isOpen)
        XCTAssertEqual(
          fixture.runtime.commandPaletteController.feedback,
          "SSH secret delivery may be incomplete. Inspect or clear terminal input before deliberately trying again."
        )
      }
    }

    XCTAssertEqual(adapter.deliveryCount, 4)
    XCTAssertEqual(pasteboard.changeCount, pasteboardChangeCount)
    XCTAssertEqual(
      exactIDs.compactMap {
        fixture.runtime.commandRoutingRuntime.shortcutMap.primaryShortcut(for: $0)?.shortcut
      },
      [Shortcut("ctrl-option-i"), Shortcut("ctrl-option-k")])
    XCTAssertEqual(adapter.sshPrepareRequests.count, 1)
    let launchRequest = try XCTUnwrap(adapter.sshPrepareRequests.first)
    let runtimeSurface = [
      String(describing: launchRequest.argv.executable),
      String(describing: launchRequest.argv.arguments),
      String(describing: launchRequest.environment),
      String(describing: lifecycle.events),
      String(describing: fixture.runtime.commandPaletteController.renderModel),
    ].joined(separator: "\n")
    XCTAssertFalse(Self.containsProhibitedValue(runtimeSurface))
    XCTAssertEqual(diagnostics.values.count, 4)

    for identity in Self.dispatchForbiddenIdentities(
      profileID: fixture.profile.id,
      credentialIDs: [credentialID, fixture.privateKeyCredentialID],
      paneID: paneID)
    {
      for surface in insertionSurfaces {
        XCTAssertFalse(
          surface.value.contains(identity),
          "\(surface.name) contained a prohibited identity")
      }
    }

    let files = try Self.actualArtifacts(at: root)
    let artifactNames = String(describing: files.keys.sorted())
    XCTAssertTrue(files.keys.contains("server.sqlite"), artifactNames)
    XCTAssertTrue(files.keys.contains("server.sqlite-wal"), artifactNames)
    XCTAssertTrue(files.keys.contains("server.sqlite-shm"), artifactNames)
    XCTAssertTrue(files.keys.contains("runtime.trace.ndjson"))
    for (name, data) in files {
      for forbidden in Self.fileForbiddenValues {
        XCTAssertNil(
          data.range(of: Data(forbidden.utf8)),
          "A prohibited value escaped into \(name)")
      }
    }

  }

  func testUIEvidenceUsesOnlyExplicitDebugEnvironmentSwitches() {
    XCTAssertEqual(
      SSHSecretInsertionUIEvidenceHarness.environmentKey, "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE")
    XCTAssertEqual(
      SSHSecretInsertionUIEvidenceHarness.outcomeEnvironmentKey,
      "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_OUTCOME")
    XCTAssertEqual(
      SSHSecretInsertionUIEvidenceHarness.keymapEnvironmentKey,
      "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_KEYMAP")
  }

  private static let secret = Data("secret-sentinel-ssh-secret-insertion-5c38".utf8)
  private static let fileForbiddenValues = [
    "secret-sentinel-ssh-secret-insertion-5c38",
    "raw-error-sentinel-ssh-secret-insertion",
    "/private/tmp/path-sentinel-ssh-secret-insertion",
  ]
  private static let sentinels =
    fileForbiddenValues + [
      "host-sentinel-ssh-secret-insertion.invalid",
      "username-sentinel-ssh-secret-insertion",
      "pane-sentinel-ssh-secret-insertion",
      "profile-sentinel-ssh-secret-insertion",
      "credential-sentinel-ssh-secret-insertion",
    ]
  private static let target = SSHSecretInsertionTarget(
    paneContentID: "pane-sentinel-ssh-secret-insertion",
    profileID: UUID(uuidString: "67d4e0d2-8b0a-4f59-a76d-321227d8b22b")!,
    processGeneration: SSHProcessGeneration(),
    purpose: .loginPassword,
    credentialID: SSHCredentialID(
      UUID(uuidString: "9d7c85b4-a5ec-40e4-8368-4434882a9adb")!))

  private static func containsSentinel(_ value: String) -> Bool {
    sentinels.contains(where: value.contains)
  }

  private static func containsProhibitedValue(_ value: String) -> Bool {
    fileForbiddenValues.contains(where: value.contains)
  }

  private static func actualArtifacts(at root: URL) throws -> [String: Data] {
    let urls = try FileManager.default.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: [.isRegularFileKey])
    return try Dictionary(
      uniqueKeysWithValues: urls.compactMap { url in
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          return nil
        }
        return (url.lastPathComponent, try Data(contentsOf: url))
      })
  }

  private static func activityRows(in database: AppDatabase) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM activity_events").map(String.init(describing:))
    }
  }

  private static func dispatchForbiddenIdentities(
    profileID: UUID,
    credentialIDs: [SSHCredentialID],
    paneID: PaneContentID
  ) -> [String] {
    [
      profileID.uuidString,
      paneID.rawValue,
      "host-sentinel-ssh-secret-insertion.invalid",
      "username-sentinel-ssh-secret-insertion",
    ] + credentialIDs.map(\.rawValue.uuidString) + fileForbiddenValues
  }
}

private final class SSHSecretInsertionPrivacyDiagnosticCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String: String]] = []

  var values: [[String: String]] { lock.withLock { storage } }

  func record(_ fields: [String: String]) {
    lock.withLock { storage.append(fields) }
  }
}
