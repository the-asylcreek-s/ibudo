import AppKit
import CryptoKit
import Foundation
import GRDB
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI
import XCTest

@testable import IbudoAppShell
@testable import IbudoStorage

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
final class SSH07PrivacyAcceptanceTests: XCTestCase {
  func testInitializationFailureRemovesFixtureDatabaseAndSidecars() throws {
    let root = fixtureRoot("initialization-failure")
    XCTAssertThrowsError(
      try SSH07DisposableAcceptanceHarness(
        rootURL: root,
        bootstrap: { databaseURL in
          let files =
            [databaseURL]
            + ["-wal", "-shm", "-journal"].map {
              URL(fileURLWithPath: databaseURL.path + $0)
            }
          for file in files {
            try Data("fixture".utf8).write(to: file)
          }
          throw SSH07InjectedFailure.bootstrap
        }
      )
    )
    assertFixtureRemoved(root)
  }

  func testCanonicalSnapshotFailureRemovesFixtureDatabaseAndSidecars() async throws {
    let root = fixtureRoot("snapshot-failure")
    let harness = try SSH07DisposableAcceptanceHarness(
      rootURL: root,
      snapshot: { _, _ in throw SSH07InjectedFailure.snapshot }
    )
    do {
      _ = try await harness.exercise()
      XCTFail("Expected canonical snapshot failure")
    } catch SSH07InjectedFailure.snapshot {
    }
    assertFixtureRemoved(root)
  }

  func testDisposableAcceptanceHarnessCapturesPrivacyRenderingAndStorageEvidence()
    async throws
  {
    let harness = try SSH07DisposableAcceptanceHarness()
    #if IBUDO_COMPONENT_TESTS
      let evidence = try await harness.exercise()
    #else
      let evidence = try await harness.exercise { image, name in
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        self.add(attachment)
      }
    #endif

    XCTAssertEqual(evidence.validProfileCount, 1)
    XCTAssertEqual(evidence.invalidProfileCount, 3)
    XCTAssertEqual(evidence.recoverableInvalidProfileCount, 1)
    XCTAssertEqual(evidence.ineligibleInvalidProfileCount, 2)
    XCTAssertEqual(
      evidence.renderedStates,
      [.loading, .empty, .noResults, .rows, .initialFailure, .refreshFailure, .mutationFailure]
    )
    XCTAssertTrue((1...100).contains(evidence.traceRecordCount))
    XCTAssertTrue(evidence.traceDiagnosticCodes.contains("requires_confirmation"))
    XCTAssertEqual(evidence.traceLeaks, [])
    XCTAssertTrue((1...100).contains(evidence.activityRecordCount))
    XCTAssertTrue(evidence.activityDiagnosticCodes.contains("requires_confirmation"))
    XCTAssertEqual(evidence.activityLeaks, [])
    XCTAssertTrue((1...100).contains(evidence.lifecycleRecordCount))
    XCTAssertTrue(
      evidence.lifecycleMessages.contains {
        $0.contains("command_routing.dispatch.requires_confirmation")
      }
    )
    XCTAssertEqual(evidence.lifecycleLeaks, [])
    XCTAssertEqual(Set(SSH07PrivacySentinels.values).count, SSH07PrivacySentinels.values.count)
    #if !IBUDO_COMPONENT_TESTS
      XCTAssertEqual(Set(evidence.attachmentNames), Set(SSH07ExpectedAttachmentNames.all))
    #endif
    #if IBUDO_COMPONENT_TESTS
      XCTAssertTrue(evidence.canonicalStorageUnchanged)
    #endif
    XCTAssertTrue(evidence.disposableStorageRemoved)
  }

  private func fixtureRoot(_ suffix: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh07-acceptance-\(suffix)-\(UUID().uuidString)",
      isDirectory: true
    )
  }

  private func assertFixtureRemoved(_ root: URL) {
    let database = root.appendingPathComponent("acceptance.sqlite")
    let paths =
      [root, database]
      + ["-wal", "-shm", "-journal"].map {
        URL(fileURLWithPath: database.path + $0)
      }
    XCTAssertTrue(paths.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  }
}

private enum SSH07InjectedFailure: Error {
  case bootstrap
  case snapshot
}

private enum SSH07AcceptanceRenderedState: String, CaseIterable, Equatable {
  case loading
  case empty
  case noResults = "no-results"
  case rows
  case initialFailure = "initial-failure"
  case refreshFailure = "refresh-failure"
  case mutationFailure = "mutation-failure"
}

private struct SSH07AcceptanceEvidence {
  let validProfileCount: Int
  let invalidProfileCount: Int
  let recoverableInvalidProfileCount: Int
  let ineligibleInvalidProfileCount: Int
  let renderedStates: [SSH07AcceptanceRenderedState]
  let traceRecordCount: Int
  let traceDiagnosticCodes: Set<String>
  let traceLeaks: [String]
  let activityRecordCount: Int
  let activityDiagnosticCodes: Set<String>
  let activityLeaks: [String]
  let lifecycleRecordCount: Int
  let lifecycleMessages: [String]
  let lifecycleLeaks: [String]
  let attachmentNames: [String]
  let canonicalStorageUnchanged: Bool
  let disposableStorageRemoved: Bool
}

private struct SSH07RenderingEvidence {
  let states: [SSH07AcceptanceRenderedState]
  let attachmentNames: [String]
}

private struct SSH07PrivacySinkEvidence {
  let recordCount: Int
  let diagnosticCodes: Set<String>
  let messages: [String]
  let leaks: [String]
}

private struct SSH07PrivacyEvidence {
  let trace: SSH07PrivacySinkEvidence
  let activity: SSH07PrivacySinkEvidence
  let lifecycle: SSH07PrivacySinkEvidence
}

private enum SSH07ExpectedAttachmentNames {
  static let panelStates = SSH07AcceptanceRenderedState.allCases.flatMap { state in
    ["ssh07-panel-\(state.rawValue)-min", "ssh07-panel-\(state.rawValue)-ideal"]
  }
  static let all =
    panelStates + [
      "ssh07-recovery-editor-eligible",
      "ssh07-invalid-revision-delete-reimport",
      "ssh07-unsafe-metadata-delete-reimport",
    ]
}

@MainActor
private final class SSH07DisposableAcceptanceHarness {
  typealias Bootstrap = (URL) throws -> AppDatabase
  typealias Snapshot = ([URL], FileManager) throws -> [String: SSH07FileSnapshot]

  private let fileManager: FileManager
  private let rootURL: URL
  private let databaseURL: URL
  private let database: AppDatabase
  private let canonicalURLs: [URL]
  private let snapshot: Snapshot

  init(
    rootURL requestedRootURL: URL? = nil,
    bootstrap: @escaping Bootstrap = { databaseURL in
      try DatabaseBootstrapper(
        pathResolver: .testing(databaseURL: databaseURL)
      ).bootstrap().database
    },
    snapshot: Snapshot? = nil
  ) throws {
    let fileManager = FileManager.default
    let rootURL =
      requestedRootURL
      ?? fileManager.temporaryDirectory.appendingPathComponent(
        "ibudo-ssh07-acceptance-\(UUID().uuidString)",
        isDirectory: true
      )
    let fixture = try Self.makeFixture(
      rootURL: rootURL,
      fileManager: fileManager,
      bootstrap: bootstrap
    )
    self.fileManager = fileManager
    self.rootURL = rootURL
    databaseURL = fixture.databaseURL
    database = fixture.database
    canonicalURLs = fixture.canonicalURLs
    self.snapshot = snapshot ?? Self.snapshot
  }

  func exercise(
    attachImage: (NSImage, String) -> Void = { _, _ in }
  ) async throws -> SSH07AcceptanceEvidence {
    var cleaned = false
    defer {
      if !cleaned { cleanupIgnoringErrors() }
    }
    let canonicalBefore = try snapshot(canonicalURLs, fileManager)
    let store = SSHProfileStore(database: database)
    try seed(store: store)
    let results = try store.listProfiles()
    let recoveryCounts = try recoveryCounts(store: store, results: results)
    let renderingEvidence = try await renderAcceptanceStates(store: store, attachImage: attachImage)
    let privacyEvidence = try await capturePrivacyEvidence(store: store)
    let canonicalAfter = try snapshot(canonicalURLs, fileManager)
    try cleanup()
    cleaned = true
    return SSH07AcceptanceEvidence(
      validProfileCount: results.count { if case .valid = $0 { true } else { false } },
      invalidProfileCount: results.count { if case .invalid = $0 { true } else { false } },
      recoverableInvalidProfileCount: recoveryCounts.available,
      ineligibleInvalidProfileCount: recoveryCounts.unavailable,
      renderedStates: renderingEvidence.states,
      traceRecordCount: privacyEvidence.trace.recordCount,
      traceDiagnosticCodes: privacyEvidence.trace.diagnosticCodes,
      traceLeaks: privacyEvidence.trace.leaks,
      activityRecordCount: privacyEvidence.activity.recordCount,
      activityDiagnosticCodes: privacyEvidence.activity.diagnosticCodes,
      activityLeaks: privacyEvidence.activity.leaks,
      lifecycleRecordCount: privacyEvidence.lifecycle.recordCount,
      lifecycleMessages: privacyEvidence.lifecycle.messages,
      lifecycleLeaks: privacyEvidence.lifecycle.leaks,
      attachmentNames: renderingEvidence.attachmentNames,
      canonicalStorageUnchanged: canonicalBefore == canonicalAfter,
      disposableStorageRemoved: fixtureIsRemoved
    )
  }

  private static func makeFixture(
    rootURL: URL,
    fileManager: FileManager,
    bootstrap: Bootstrap
  ) throws -> (databaseURL: URL, database: AppDatabase, canonicalURLs: [URL]) {
    let databaseURL = rootURL.appendingPathComponent("acceptance.sqlite")
    do {
      try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
      let database = try bootstrap(databaseURL)
      do {
        let canonicalDatabase = try DatabasePathResolver.production(
          storageNamespace: "IbudoDebug"
        ).databaseURL()
        return (databaseURL, database, databaseAndSidecars(canonicalDatabase))
      } catch {
        try? database.close()
        throw error
      }
    } catch {
      try? removeFixture(rootURL, fileManager: fileManager)
      throw error
    }
  }

  private func cleanup() throws {
    var firstError: Error?
    do {
      try database.close()
    } catch {
      firstError = error
    }
    do {
      try Self.removeFixture(rootURL, fileManager: fileManager)
    } catch {
      if firstError == nil { firstError = error }
    }
    if let firstError { throw firstError }
  }

  private func cleanupIgnoringErrors() {
    try? cleanup()
  }

  private var fixtureIsRemoved: Bool {
    Self.databaseAndSidecars(databaseURL).allSatisfy {
      !fileManager.fileExists(atPath: $0.path)
    } && !fileManager.fileExists(atPath: rootURL.path)
  }

  private static func removeFixture(_ rootURL: URL, fileManager: FileManager) throws {
    guard fileManager.fileExists(atPath: rootURL.path) else { return }
    try fileManager.removeItem(at: rootURL)
  }

  private func seed(store: SSHProfileStore) throws {
    try store.insert(profile: SSH07PrivacySentinels.unlinkedProfile)
    let credentialID = SSHCredentialID(SSH07PrivacySentinels.credentialID)
    let credentialStore = SSHCredentialStore(
      database: database,
      commitTimestamp: { _ in SSH07PrivacySentinels.profile.updatedAt })
    try credentialStore.recordPendingDeletion(credentialID: credentialID)
    let linked = try credentialStore.replaceProfileCredentialLinks(
      profileID: SSH07PrivacySentinels.profileID,
      expectedRevision: SSHProfileRevision(
        SSH07PrivacySentinels.unlinkedProfile.profileRevision),
      links: [
        SSHCredentialLinkWrite(
          purpose: .loginPassword,
          credentialID: credentialID)
      ])
    guard linked.success?.profile == SSH07PrivacySentinels.profile else {
      throw SSH07AcceptanceFailure.fixture
    }
    try insertRawProfile(
      id: SSH07PrivacySentinels.eligibleInvalidID,
      revision: 1,
      displayName: "",
      address: SSH07PrivacySentinels.eligibleInvalidAddress,
      sourceID: nil
    )
    try insertRawProfile(
      id: SSH07PrivacySentinels.invalidRevisionID,
      revision: SSH07PrivacySentinels.invalidRevision,
      displayName: "",
      address: SSH07PrivacySentinels.invalidRevisionAddress,
      sourceID: nil
    )
    try insertRawProfile(
      id: SSH07PrivacySentinels.unsafeMetadataID,
      revision: 1,
      displayName: "",
      address: SSH07PrivacySentinels.unsafeMetadataAddress,
      sourceID: SSH07PrivacySentinels.unsafeMetadata
    )
  }

  private func insertRawProfile(
    id: UUID,
    revision: Int64,
    displayName: String,
    address: String,
    sourceID: DatabaseValueConvertible?
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite,
           source_id, created_at, updated_at)
          VALUES (?, ?, ?, ?, 'agent_or_default', 0, ?, 1, 2)
          """,
        arguments: [id.uuidString, revision, displayName, address, sourceID]
      )
    }
  }

  private func recoveryCounts(
    store: SSHProfileStore,
    results: [SSHProfileReadResult]
  ) throws -> (available: Int, unavailable: Int) {
    var available = 0
    var unavailable = 0
    for result in results {
      guard case .invalid(let invalid) = result else { continue }
      guard let profileID = invalid.profileID else {
        unavailable += 1
        continue
      }
      switch try store.recoveryIntent(id: profileID) {
      case .available:
        available += 1
      case .unavailable:
        unavailable += 1
      case .missing, .failed:
        throw SSH07AcceptanceFailure.loader
      }
    }
    return (available, unavailable)
  }

  private func renderAcceptanceStates(
    store: SSHProfileStore,
    attachImage: (NSImage, String) -> Void
  ) async throws -> SSH07RenderingEvidence {
    let loadedRuntime = SSHProfileRuntimeStore(loadProfiles: store.listProfiles)
    loadedRuntime.refresh()
    await loadedRuntime.waitForPendingLoadForTesting()
    let loadedSnapshot = try loadedSnapshot(from: loadedRuntime.snapshot)
    let loadedProjection = try XCTUnwrap(loadedRuntime.panelProjection)
    var rendered: [SSH07AcceptanceRenderedState] = []
    var attachmentNames: [String] = []

    try render(
      state: SSHProfilesPanelState(),
      snapshot: .initialLoading,
      projection: nil,
      expecting: .loading,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )
    let empty = SSHProfilesLoadedSnapshot(validProfiles: [], invalidProfiles: [])
    try render(
      state: SSHProfilesPanelState(),
      snapshot: .loaded(empty),
      projection: SSHProfilesPanelProjection.make(loadedSnapshot: empty),
      expecting: .empty,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )
    try render(
      state: SSHProfilesPanelState(query: "SSH07_NO_RESULTS_SENTINEL"),
      snapshot: .loaded(loadedSnapshot),
      projection: loadedProjection,
      expecting: .noResults,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )
    try render(
      state: SSHProfilesPanelState(),
      snapshot: .loaded(loadedSnapshot),
      projection: loadedProjection,
      expecting: .rows,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )

    let initialFailureRuntime = SSHProfileRuntimeStore { throw SSH07AcceptanceFailure.loader }
    initialFailureRuntime.refresh()
    await initialFailureRuntime.waitForPendingLoadForTesting()
    try render(
      state: SSHProfilesPanelState(),
      snapshot: initialFailureRuntime.snapshot,
      projection: nil,
      expecting: .initialFailure,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )

    let sequence = SSH07AcceptanceLoaderSequence([
      .success(try store.listProfiles()), .failure,
    ])
    let refreshFailureRuntime = SSHProfileRuntimeStore(loadProfiles: sequence.load)
    refreshFailureRuntime.refresh()
    await refreshFailureRuntime.waitForPendingLoadForTesting()
    refreshFailureRuntime.refresh()
    await refreshFailureRuntime.waitForPendingLoadForTesting()
    try render(
      state: SSHProfilesPanelState(),
      snapshot: refreshFailureRuntime.snapshot,
      projection: try XCTUnwrap(refreshFailureRuntime.panelProjection),
      expecting: .refreshFailure,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )

    let mutationState = SSHProfilesPanelState()
    let mutationRequest = ActionRequest(
      id: "ssh.set_profile_favorite",
      payload: ["profile_id": .string(SSH07PrivacySentinels.profile.id.uuidString)]
    )
    mutationState.dispatch(mutationRequest, context: ActionContextSnapshot()) { request, _, _ in
      .failed(
        ActionDispatchFailure(
          message: "SSH profile operation failed.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: request.id,
            domain: .ssh,
            severity: .error,
            recovery: .retryable,
            message: "SSH profile operation failed.",
            diagnosticCode: "ssh_profile_transaction_failed"
          )
        )
      )
    }
    try render(
      state: mutationState,
      snapshot: .loaded(loadedSnapshot),
      projection: loadedProjection,
      expecting: .mutationFailure,
      into: &rendered,
      attachmentNames: &attachmentNames,
      attachImage: attachImage
    )
    attachmentNames += try renderSupplementalEvidence(store: store, attachImage: attachImage)
    return SSH07RenderingEvidence(states: rendered, attachmentNames: attachmentNames)
  }

  private func render(
    state: SSHProfilesPanelState,
    snapshot: SSHProfilesRuntimeSnapshot,
    projection: SSHProfilesPanelProjection?,
    expecting expected: SSH07AcceptanceRenderedState,
    into rendered: inout [SSH07AcceptanceRenderedState],
    attachmentNames: inout [String],
    attachImage: (NSImage, String) -> Void
  ) throws {
    let model = SSHProfilesPanelModel(snapshot: snapshot, projection: projection, state: state)
    let widths = [
      ("min", AppChromeStyle.rightSidebarMinimumWidth),
      ("ideal", AppChromeStyle.rightSidebarIdealWidth),
    ]
    for (widthName, width) in widths {
      let panel = SSHProfilesPanelView(
        model: model,
        state: state,
        context: { ActionContextSnapshot() },
        dispatch: { _, _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "Acceptance fixture action is unavailable.",
              diagnosticCode: "ssh07_acceptance_unavailable"
            )
          )
        },
        refresh: {}
      )
      #if IBUDO_COMPONENT_TESTS
        _ = panel.frame(width: width, height: 720)
      #else
        let name = "ssh07-panel-\(expected.rawValue)-\(widthName)"
        let image = try hostedImage(
          panel.frame(width: width, height: 720), size: .init(width: width, height: 720))
        attachImage(image, name)
        attachmentNames.append(name)
      #endif
    }
    rendered.append(expected)
  }

  private func renderSupplementalEvidence(
    store: SSHProfileStore,
    attachImage: (NSImage, String) -> Void
  ) throws -> [String] {
    guard
      case .available(let intent) = try store.recoveryIntent(
        id: SSH07PrivacySentinels.eligibleInvalidID
      )
    else {
      throw SSH07AcceptanceFailure.loader
    }
    let editor = SSHProfileEditorState(
      operation: .recovery(
        profileID: intent.profileID,
        token: intent.token,
        fieldMarkers: intent.values.fieldMarkers,
        sourceProvenance: intent.sourceProvenance
      ),
      form: SSHProfileEditorForm(recoveryValues: intent.values)
    )
    let recoveryView = SSHProfileEditorView(editor: editor, save: { _ in }, cancel: {})
      .frame(width: 540, height: 720)
    let revisionSnapshot = try invalidOnlySnapshot(
      store: store,
      profileID: SSH07PrivacySentinels.invalidRevisionID
    )
    let metadataSnapshot = try invalidOnlySnapshot(
      store: store,
      profileID: SSH07PrivacySentinels.unsafeMetadataID
    )
    let revisionPanel = invalidOnlyPanel(snapshot: revisionSnapshot)
      .frame(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)
    let metadataPanel = invalidOnlyPanel(snapshot: metadataSnapshot)
      .frame(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)

    #if IBUDO_COMPONENT_TESTS
      _ = recoveryView
      _ = revisionPanel
      _ = metadataPanel
      return []
    #else
      let fixtures: [(String, NSImage)] = [
        (
          "ssh07-recovery-editor-eligible",
          try hostedImage(recoveryView, size: NSSize(width: 540, height: 720))
        ),
        (
          "ssh07-invalid-revision-delete-reimport",
          try hostedImage(
            revisionPanel,
            size: NSSize(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)
          )
        ),
        (
          "ssh07-unsafe-metadata-delete-reimport",
          try hostedImage(
            metadataPanel,
            size: NSSize(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)
          )
        ),
      ]
      for (name, image) in fixtures {
        attachImage(image, name)
      }
      return fixtures.map(\.0)
    #endif
  }

  private func invalidOnlySnapshot(
    store: SSHProfileStore,
    profileID: UUID
  ) throws -> SSHProfilesLoadedSnapshot {
    let result = try XCTUnwrap(
      try store.listProfiles().first { result in
        guard case .invalid(let invalid) = result else { return false }
        return invalid.profileID == profileID
      }
    )
    guard case .invalid(let invalid) = result else { throw SSH07AcceptanceFailure.loader }
    return SSHProfilesLoadedSnapshot(
      validProfiles: [],
      invalidProfiles: [
        try SSHProfilesInvalidRowInput(
          profileID: invalid.profileID,
          reasonCodes: invalid.reasonCodes
        )
      ]
    )
  }

  private func invalidOnlyPanel(snapshot: SSHProfilesLoadedSnapshot) -> SSHProfilesPanelView {
    let state = SSHProfilesPanelState()
    return SSHProfilesPanelView(
      model: SSHProfilesPanelModel(
        snapshot: .loaded(snapshot),
        projection: SSHProfilesPanelProjection.make(loadedSnapshot: snapshot),
        state: state
      ),
      state: state,
      context: { ActionContextSnapshot() },
      dispatch: { _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Acceptance fixture action is unavailable.",
            diagnosticCode: "ssh07_acceptance_unavailable"
          )
        )
      },
      refresh: {}
    )
  }

  #if !IBUDO_COMPONENT_TESTS
    private func hostedImage<Content: View>(
      _ content: Content,
      size: NSSize
    ) throws -> NSImage {
      let hostingView = NSHostingView(rootView: content)
      hostingView.frame = NSRect(origin: .zero, size: size)
      hostingView.layoutSubtreeIfNeeded()
      return try hostedImage(hostingView)
    }

    private func hostedImage(_ view: NSView) throws -> NSImage {
      guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else {
        throw SSH07AcceptanceFailure.render
      }
      view.cacheDisplay(in: view.bounds, to: representation)
      let image = NSImage(size: view.bounds.size)
      image.addRepresentation(representation)
      return image
    }
  #endif

  private func capturePrivacyEvidence(store: SSHProfileStore) async throws -> SSH07PrivacyEvidence {
    let traceSink = SSH07PrivacyTraceSink()
    let lifecycleRecorder = SSH07PrivacyLifecycleRecorder()
    let traceRecorder = RuntimeTraceRecorder(lineSink: traceSink.record)
    let activityStore = ActivityEventStore(database: database)
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: store.listProfiles)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: traceRecorder,
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { _ in true },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: store.profile(id:),
      sshProfileActionPresentation: { _ in .unavailable },
      sshLaunchAttemptScheduler: { $0() },
      recorder: lifecycleRecorder,
      workspaceTabIDGenerator: .deterministic(prefix: "ssh07-privacy-tab"),
      defaultTerminalCWD: "/tmp/ibudo-ssh07-privacy",
      workspaceIDGenerator: .deterministic(prefix: "ssh07-privacy-workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    await profileRuntime.waitForPendingLoadForTesting()
    let context = runtime.currentActionContext(focusedWindowID: "ssh07-privacy-window")

    let draft = SSH07PrivacySentinels.draft
    let encodedDraft = try SSHProfileActionDraftPayload.encode(draft)
    let createRequest = ActionRequest(
      id: "ssh.create_profile",
      payload: ["draft": .string(encodedDraft)]
    )
    _ = dispatch(createRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    let updateRequest = ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(SSH07PrivacySentinels.profile.id.uuidString),
        "expected_revision": .string(String(SSH07PrivacySentinels.profile.profileRevision)),
        "draft": .string(encodedDraft),
      ]
    )
    _ = dispatch(updateRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    let recoveryRequest = ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(SSH07PrivacySentinels.eligibleInvalidID.uuidString),
        "recovery_token": .string(SSH07PrivacySentinels.recoveryToken),
        "draft": .string(encodedDraft),
      ]
    )
    _ = dispatch(recoveryRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    guard
      case .succeeded(let invalidDeletionToken) = try store.invalidDeletionToken(
        id: SSH07PrivacySentinels.invalidRevisionID)
    else { throw SSH07AcceptanceFailure.invalidDeletion }
    let deletionRequest = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(SSH07PrivacySentinels.invalidRevisionID.uuidString),
        "invalid_row_token": .string(invalidDeletionToken.encodedValue),
      ]
    )
    let deletionPrompt = dispatch(
      deletionRequest,
      context: context,
      runtime: runtime,
      recorder: lifecycleRecorder
    )
    guard case .requiresConfirmation(let prompt) = deletionPrompt else {
      throw SSH07AcceptanceFailure.invalidDeletion
    }
    guard
      case .succeeded = dispatch(
        deletionRequest,
        context: context,
        runtime: runtime,
        recorder: lifecycleRecorder,
        confirmation: .confirmed(prompt.id)
      ), try store.profile(id: SSH07PrivacySentinels.invalidRevisionID) == nil
    else { throw SSH07AcceptanceFailure.invalidDeletion }

    runtime.commandPaletteController.open(context: context)
    runtime.commandPaletteController.updateQuery(SSH07PrivacySentinels.profile.displayName)
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    let traceLines = traceSink.lines
    let activityRecords = try activityStore.recent(limit: 100)
    let activityMessages = activityRecords.map { String(describing: $0) }
    let lifecycleMessages = lifecycleRecorder.events.map(\.message)
    return SSH07PrivacyEvidence(
      trace: SSH07PrivacySinkEvidence(
        recordCount: traceLines.count,
        diagnosticCodes: Self.traceDiagnosticCodes(traceLines),
        messages: traceLines,
        leaks: Self.leaks(in: traceLines, additionalSentinels: [invalidDeletionToken.encodedValue])
      ),
      activity: SSH07PrivacySinkEvidence(
        recordCount: activityRecords.count,
        diagnosticCodes: Set(activityRecords.compactMap(\.draft.diagnosticCode)),
        messages: activityMessages,
        leaks: Self.leaks(
          in: activityMessages,
          additionalSentinels: [invalidDeletionToken.encodedValue]
        )
      ),
      lifecycle: SSH07PrivacySinkEvidence(
        recordCount: lifecycleMessages.count,
        diagnosticCodes: Set(
          lifecycleMessages.compactMap(Self.lifecycleDiagnosticCode)
        ),
        messages: lifecycleMessages,
        leaks: Self.leaks(
          in: lifecycleMessages,
          additionalSentinels: [invalidDeletionToken.encodedValue]
        )
      )
    )
  }

  private static func leaks(
    in messages: [String],
    additionalSentinels: [String] = []
  ) -> [String] {
    (SSH07PrivacySentinels.values + additionalSentinels).filter { sentinel in
      messages.contains { $0.contains(sentinel) }
    }
  }

  private static func traceDiagnosticCodes(_ lines: [String]) -> Set<String> {
    Set(
      lines.compactMap { line in
        guard
          let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let attributes = object["attributes"] as? [String: Any]
        else { return nil }
        return attributes["diagnostic.code"] as? String
      })
  }

  private static func lifecycleDiagnosticCode(_ message: String) -> String? {
    guard let range = message.range(of: "diagnostic_code=") else { return nil }
    return String(message[range.upperBound...].prefix { !$0.isWhitespace })
  }

  private func dispatch(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime,
    recorder: AppLifecycleRecording,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "ssh07_privacy_acceptance",
        confirmation: confirmation,
        tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
      )
    }
  }

  private func loadedSnapshot(
    from snapshot: SSHProfilesRuntimeSnapshot
  ) throws -> SSHProfilesLoadedSnapshot {
    guard case .loaded(let loaded) = snapshot else { throw SSH07AcceptanceFailure.loader }
    return loaded
  }

  private static func databaseAndSidecars(_ databaseURL: URL) -> [URL] {
    [
      databaseURL,
      URL(fileURLWithPath: databaseURL.path + "-wal"),
      URL(fileURLWithPath: databaseURL.path + "-shm"),
      URL(fileURLWithPath: databaseURL.path + "-journal"),
    ]
  }

  private static func snapshot(
    _ urls: [URL],
    fileManager: FileManager
  ) throws -> [String: SSH07FileSnapshot] {
    try Dictionary(
      uniqueKeysWithValues: urls.map { url in
        guard fileManager.fileExists(atPath: url.path) else {
          return (url.path, .absent)
        }
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (url.path, .present(byteCount: data.count, sha256: digest))
      })
  }
}

private enum SSH07FileSnapshot: Equatable {
  case absent
  case present(byteCount: Int, sha256: String)
}

private enum SSH07AcceptanceFailure: Error {
  case fixture
  case loader
  case render
  case invalidDeletion
}

private final class SSH07AcceptanceLoaderSequence: @unchecked Sendable {
  enum Step {
    case success([SSHProfileReadResult])
    case failure
  }

  private let lock = NSLock()
  private var steps: [Step]

  init(_ steps: [Step]) {
    self.steps = steps
  }

  func load() throws -> [SSHProfileReadResult] {
    let step = lock.withLock { steps.removeFirst() }
    switch step {
    case .success(let profiles):
      return profiles
    case .failure:
      throw SSH07AcceptanceFailure.loader
    }
  }
}

private final class SSH07PrivacyTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] { lock.withLock { storedLines } }

  func record(_ line: String) {
    lock.withLock { storedLines.append(line) }
  }
}

private final class SSH07PrivacyLifecycleRecorder: AppLifecycleRecording, @unchecked Sendable {
  private let lock = NSLock()
  private var storedEvents: [LifecycleEvent] = []

  var events: [LifecycleEvent] { lock.withLock { storedEvents } }

  func record(_ event: LifecycleEvent) {
    lock.withLock { storedEvents.append(event) }
  }
}
