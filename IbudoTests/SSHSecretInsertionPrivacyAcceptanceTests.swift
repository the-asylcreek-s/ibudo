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

  /// Drives managed secret insertion end to end through the production runtime composition. Only
  /// the protected-owner delivery is replaced by a recording one.
  func testManagedSecretInsertionLeavesNoProhibitedValuesInRuntimeSurfacesOrFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh-secret-insertion-privacy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock {
      try FileManager.default.removeItem(at: root)
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    let traceURL = root.appendingPathComponent("runtime.trace.ndjson")
    let owner = try await SSHCredentialOwnerFixture(directory: root)
    // Opened after the owner creates server.sqlite; opening first would create an empty file.
    let database = try owner.openDatabase()
    addTeardownBlock { @MainActor in
      owner.stop()
      try? database.close()
    }
    let journalMode = try await database.queue.writeWithoutTransaction { db in
      let mode = try String.fetchOne(db, sql: "PRAGMA journal_mode=WAL")
      try db.execute(sql: "PRAGMA wal_autocheckpoint=0")
      return mode
    }
    XCTAssertEqual(journalMode, "wal")
    let loginID = SSHCredentialID(UUID(uuidString: "c275bbec-df74-474c-859a-598be591edf0")!)
    let keyID = SSHCredentialID(UUID(uuidString: "ee964163-aae8-4892-9561-8b7a2a71637b")!)
    try await owner.service.recordPendingDeletion(loginID)
    try await owner.service.recordPendingDeletion(keyID)
    let outcome = try await owner.service.commit(
      .create(
        try SSHProfileEditableDraft(
          displayName: "profile-name-sentinel-ssh-secret-insertion",
          address: "host-sentinel-ssh-secret-insertion.invalid",
          username: "username-sentinel-ssh-secret-insertion")),
      links: [
        SSHCredentialLinkMutation(purpose: .loginPassword, credentialID: loginID),
        SSHCredentialLinkMutation(purpose: .privateKeyPassphrase, credentialID: keyID),
        SSHCredentialLinkMutation(purpose: .administratorPassword, credentialID: loginID),
      ])
    guard case .committed(let created?, _) = outcome else { return XCTFail("profile not created") }
    let profile = created

    let server = LocalServerService(
      socketPath: "/unused-secret-insertion-fixture.sock",
      client: ServerServiceClient(transport: SSHSecretInsertionOwnerTransport()))
    let binding = ManagedSSHServerBootstrap(localServer: server)
    _ = try await binding.sessionService()

    let secret = Self.secret
    let diagnostics = SSHSecretInsertionPrivacyDiagnosticCollector()
    let lifecycle = InMemoryLifecycleRecorder()
    let delivery = SSHSecretInsertionRecordingDelivery()
    let traceWriter = RuntimeTraceFileWriter(traceURL: traceURL)
    let profiles = owner.profiles
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: { try await profiles.profiles().value })
    let pasteboard = NSPasteboard(name: .init("ssh-secret-insertion-privacy-\(UUID().uuidString)"))
    pasteboard.clearContents()
    let pasteboardChangeCount = pasteboard.changeCount
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: server, localBinding: binding, configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(writer: traceWriter),
      activityEventStore: owner.activity, pasteboard: pasteboard,
      copyToPasteboard: { _ in }, pasteboardCopyResult: { _ in false },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: profiles.profile(id:),
      readLocalSSHCredentialProfile: owner.service.profile(id:),
      sshCredentialRetrieve: { id in [loginID, keyID].contains(id) ? .success(secret) : .failure(.itemMissing) },
      sshSecretInsertionDiagnostics: diagnostics.record,
      sshSecretDeliveryPreparerForTesting: delivery.prepare,
      recorder: lifecycle,
      terminalRuntimeAdapterFactory: { _, _, _ in SSHSecretInsertionManagedTerminalAdapter() })
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in
      window.contentView = nil
      Self.hostedWindows.append(window)
      AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
      // A live SSH pane makes quit require confirmation; the default shows a modal NSAlert.
      _ = await runtime.applicationWillTerminate(confirmQuit: { true }).value
    }

    // The server creates an SSH pane on connect; here the pane is prepared as its row arrives.
    await profileRuntime.waitForPendingLoadForTesting()
    let store = runtime.selectedWorkspaceTabStore
    guard let identity = try? SSHPaneLaunchIdentity(profile: profile),
      case .created(let paneID) = store.createSSHTerminalPane(launchIdentity: identity),
      let tab = store.selectedTab, let pane = tab.paneContents.first(where: { $0.id == paneID })
    else { return XCTFail("SSH pane not created") }
    let registry = runtime.terminalRuntimeRegistry
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: paneID.rawValue,
      generation: "generation-\(paneID.rawValue)", terminalID: "terminal-\(paneID.rawValue)",
      profileID: profile.id.uuidString, profileRevision: 1)
    _ = registry.prepareManagedSSHTerminal(
      ManagedSSHTerminalPreparationRequest(
        workspaceTabID: tab.id, paneContentID: paneID, paneIndex: pane.displayIndex,
        launchIdentity: try XCTUnwrap(pane.sshTerminalContext).launchIdentity, resource: resource,
        effectiveConfiguration: nil))
    try await attachAndFocus(paneID: paneID, window: window, runtime: runtime)

    let invocations: [(ActionID, SSHCredentialPurpose, SSHSecretDeliveryResult)] = [
      (SSHSecretInsertionActionID.loginPassword, .loginPassword, .delivered),
      (SSHSecretInsertionActionID.privateKeyPassphrase, .privateKeyPassphrase, .delivered),
      (SSHSecretInsertionActionID.administratorPassword, .administratorPassword, .delivered),
      (SSHSecretInsertionActionID.administratorPassword, .administratorPassword, .failedMayBePartial),
    ]
    let insertionContext = runtime.currentActionContext(focusedWindowID: "main-window")
    XCTAssertEqual(insertionContext.keyboardOwnerPane?.id, paneID)
    let palette = runtime.commandPaletteController
    let refusals = PaletteRefusals(palette)
    var insertionSurfaces: [(name: String, value: String)] = []

    for (actionID, purpose, deliveryResult) in invocations {
      registry.applyManagedSSHConnection(
        try Self.connectionSnapshot(purpose.managedConnectionState, resource: resource),
        for: paneID)
      delivery.result = deliveryResult
      XCTAssertEqual(
        runtime.actionDispatcher.availability(ActionRequest(id: actionID), context: insertionContext),
        .available)
      palette.open(context: insertionContext)
      palette.updateQuery("Insert SSH")
      await palette.waitForPendingSearchForTesting()
      let matchingIndexes = palette.flatRows.indices.filter {
        palette.flatRows[$0].primaryAction.actionID == actionID
      }
      XCTAssertEqual(matchingIndexes.count, 1)
      palette.moveSelection(try XCTUnwrap(matchingIndexes.first))
      traceWriter.flushForTesting()
      let baselineTrace = (try? Data(contentsOf: traceURL)) ?? Data()
      let baselineLifecycleCount = lifecycle.events.count
      await owner.activity.drain()
      let baselineActivity = try await owner.recentActivity(limit: 500)
      palette.runSelected()
      await palette.waitForPendingDispatchForTesting()
      traceWriter.flushForTesting()
      await owner.activity.drain()
      let currentTrace = try Data(contentsOf: traceURL)
      XCTAssertTrue(currentTrace.starts(with: baselineTrace))
      let activity = try await owner.recentActivity(limit: 500)
      insertionSurfaces.append(contentsOf: [
        ("runtime trace", String(decoding: currentTrace.dropFirst(baselineTrace.count), as: UTF8.self)),
        ("lifecycle", String(describing: Array(lifecycle.events.dropFirst(baselineLifecycleCount)))),
        ("activity", String(describing: activity.prefix(max(0, activity.count - baselineActivity.count)))),
      ])
      if deliveryResult == .failedMayBePartial {
        XCTAssertTrue(palette.isOpen)
        XCTAssertEqual(
          refusals.last,
          "SSH secret delivery may be incomplete. Inspect or clear terminal input before deliberately trying again."
        )
      }
    }

    XCTAssertEqual(
      delivery.calls.map(\.purpose),
      [.loginPassword, .privateKeyPassphrase, .administratorPassword, .administratorPassword])
    XCTAssertEqual(Set(delivery.calls.map(\.paneID)), [paneID])
    XCTAssertEqual(Set(delivery.calls.map(\.generation)), [SSHProcessGeneration(managed: resource)])
    XCTAssertEqual(delivery.delivered, Array(repeating: secret, count: 4))
    XCTAssertEqual(pasteboard.changeCount, pasteboardChangeCount)
    XCTAssertEqual(diagnostics.values.count, 4)
    let runtimeSurface = [
      String(describing: lifecycle.events), String(describing: palette.renderModel),
      String(describing: registry.sshProcessSnapshot(for: paneID)),
      String(describing: registry.sshStartupProgress(for: paneID)),
    ].joined(separator: "\n")
    XCTAssertFalse(Self.containsProhibitedValue(runtimeSurface))
    let forbiddenIdentities =
      [
        profile.id.uuidString, paneID.rawValue, "host-sentinel-ssh-secret-insertion.invalid",
        "username-sentinel-ssh-secret-insertion", loginID.rawValue.uuidString,
        keyID.rawValue.uuidString,
      ] + Self.fileForbiddenValues
    for identity in forbiddenIdentities {
      for surface in insertionSurfaces {
        XCTAssertFalse(
          surface.value.contains(identity), "\(surface.name) contained a prohibited identity")
      }
    }

    traceWriter.flushForTesting()
    let files = try Self.actualArtifacts(at: root)
    let fileNames = Set(files.keys.map { URL(fileURLWithPath: $0).lastPathComponent })
    for name in ["server.sqlite", "server.sqlite-wal", "server.sqlite-shm", "runtime.trace.ndjson"] {
      XCTAssertTrue(fileNames.contains(name), String(describing: files.keys.sorted()))
    }
    for (name, data) in files {
      for forbidden in Self.fileForbiddenValues {
        XCTAssertNil(
          data.range(of: Data(forbidden.utf8)), "A prohibited value escaped into \(name)")
      }
    }
  }

  private func attachAndFocus(
    paneID: PaneContentID, window: NSWindow, runtime: IbudoRuntime
  ) async throws {
    let registry = runtime.terminalRuntimeRegistry
    window.contentView = registry.hostView(for: paneID)
    window.makeKeyAndOrderFront(nil)
    NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
    registry.bindMainWindow(window)
    registry.resize(paneID, to: window.contentView?.bounds.size ?? CGSize(width: 800, height: 500), scale: 2)
    for _ in 0..<200 {
      window.makeKey()
      let context = runtime.currentActionContext(focusedWindowID: "main-window")
      _ = runtime.focusPaneKeyboardOwner(paneID, context: context, reason: .paneFocusAction)
      if NSApp.isActive, NSApp.keyWindow === window, registry.isFocusRealized(paneID, in: window) {
        let actionContext = runtime.currentActionContext(focusedWindowID: "main-window")
        AppShellRouteContextProvider.actionContextForWindow = { $0 === window ? actionContext : nil }
        window.makeMain()
        window.makeKey()
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("The SSH pane never realized keyboard focus")
  }

  private static func connectionSnapshot(
    _ state: ServerSSHConnectionSnapshot.State, resource: ServerSSHConnectionResource
  ) throws -> ServerSSHConnectionSnapshot {
    try JSONDecoder().decode(
      ServerSSHConnectionSnapshot.self,
      from: Data(
        """
        {"resource":{"owner":{"serverID":"\(resource.owner.serverID)","epoch":"\(resource.owner.epoch)"},
        "connectionID":"\(resource.connectionID)","generation":"\(resource.generation)",
        "terminalID":"\(resource.terminalID)","profileID":"\(resource.profileID)",
        "profileRevision":\(resource.profileRevision)},
        "state":"\(state.rawValue)","closed":false}
        """.utf8))
  }

  private static var hostedWindows: [NSWindow] = []

  private static func containsProhibitedValue(_ value: String) -> Bool {
    fileForbiddenValues.contains(where: value.contains)
  }

  private static func actualArtifacts(at root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    let enumerator = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: [.isRegularFileKey])
    while let url = enumerator?.nextObject() as? URL {
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        continue
      }
      files[String(url.path.dropFirst(root.path.count + 1))] = try Data(contentsOf: url)
    }
    return files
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
}

private final class SSHSecretInsertionPrivacyDiagnosticCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String: String]] = []

  var values: [[String: String]] { lock.withLock { storage } }

  func record(_ fields: [String: String]) {
    lock.withLock { storage.append(fields) }
  }
}

/// Stands in for the protected owner connection at the `prepareDelivery` boundary.
@MainActor
private final class SSHSecretInsertionRecordingDelivery {
  struct Call: Equatable {
    let paneID: PaneContentID
    let generation: SSHProcessGeneration
    let purpose: SSHCredentialPurpose
  }

  var result = SSHSecretDeliveryResult.delivered
  private(set) var calls: [Call] = []
  private(set) var delivered: [Data] = []

  func prepare(
    _ paneID: PaneContentID, _ generation: SSHProcessGeneration, _ purpose: SSHCredentialPurpose
  ) -> SSHSecretInsertionPreparedDelivery? {
    calls.append(Call(paneID: paneID, generation: generation, purpose: purpose))
    return SSHSecretInsertionPreparedDelivery(
      deliver: { [self] bytes in
        delivered.append(bytes)
        return result
      },
      cancel: {})
  }
}

/// A managed SSH pane's terminal host: it accepts focus, which is all the runtime needs here.
@MainActor
private final class SSHSecretInsertionManagedTerminalAdapter: TerminalRuntimeAdapter,
  ManagedSSHTerminalRuntimeAdapter
{
  private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  private var hosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] { return host }
    let host = FocusableView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    guard let host = hosts[paneContentID] else { return }
    host.window?.makeFirstResponder(host)
  }

  func blur(_ paneContentID: PaneContentID) {}
  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason)
    -> TerminalClosePolicyResult
  { .closed(paneContentID) }
  func destroy(_ paneContentID: PaneContentID) {}
  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}

/// A local owner that passes the app's capability handshake, with the identity that
/// `managedSSHTestResource` gives its connections.
private struct SSHSecretInsertionOwnerTransport: ServerServiceTransport {
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(frame["service"] as? [String: Any])
    guard service["method"] as? String == "server.info" else {
      throw ServerServiceError.unsupported
    }
    let methods = ServerSessionService.methods.union(ServerActivityWriter.methods)
      .union([ServerStorageStatus.method, ServerSessionStream.method])
      .union(ServerSSHCredentialService.methods)
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try XCTUnwrap(service["id"]), "revision": 1,
        "identity": ["serverID": "owner", "epoch": "epoch"],
        "result": [
          "hostname": "fixture", "home": "/fixture", "os": "darwin",
          "directOwnerGUI": true, "serverOwnedStorage": true, "sessionLayoutCleanup": true,
          "methods": methods.sorted(),
        ],
      ],
    ])
  }
}
