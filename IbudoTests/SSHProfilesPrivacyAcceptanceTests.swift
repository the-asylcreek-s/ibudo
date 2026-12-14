import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import SwiftUI
import XCTest

@testable import IbudoAppShell

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
final class SSHProfilesPrivacyAcceptanceTests: XCTestCase {
  func testNumericPrivacySentinelsMatchWholeTokens() {
    let leaks = SSHProfilesAcceptanceHarness.leaks(in:additionalSentinels:)
    XCTAssertEqual(leaks(["6557660208e44a43", "0.42420799", "1.60208", "60208.5"], []), [])
    for message in ["port 60208", #""60208""#, ":60208,"] {
      XCTAssertEqual(leaks([message], []), ["60208"])
    }
    XCTAssertEqual(leaks(["revision -424209"], []), ["-424209"])
    XCTAssertEqual(
      leaks(["prefixdistinctive-valuesuffix"], ["distinctive-value"]),
      ["distinctive-value"]
    )
  }

  func testAcceptanceHarnessCapturesPrivacyAndRenderingEvidence()
    async throws
  {
    let harness = try SSHProfilesAcceptanceHarness()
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
    XCTAssertEqual(
      Set(SSHProfilesPrivacySentinels.values).count, SSHProfilesPrivacySentinels.values.count)
    #if !IBUDO_COMPONENT_TESTS
      XCTAssertEqual(Set(evidence.attachmentNames), Set(SSHProfilesExpectedAttachmentNames.all))
    #endif
  }

}

private enum SSHProfilesAcceptanceRenderedState: String, CaseIterable, Equatable {
  case loading
  case empty
  case noResults = "no-results"
  case rows
  case initialFailure = "initial-failure"
  case refreshFailure = "refresh-failure"
  case mutationFailure = "mutation-failure"
}

private struct SSHProfilesAcceptanceEvidence {
  let validProfileCount: Int
  let invalidProfileCount: Int
  let renderedStates: [SSHProfilesAcceptanceRenderedState]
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
}

private struct SSHProfilesRenderingEvidence {
  let states: [SSHProfilesAcceptanceRenderedState]
  let attachmentNames: [String]
}

private struct SSHProfilesPrivacySinkEvidence {
  let recordCount: Int
  let diagnosticCodes: Set<String>
  let messages: [String]
  let leaks: [String]
}

private struct SSHProfilesPrivacyEvidence {
  let trace: SSHProfilesPrivacySinkEvidence
  let activity: SSHProfilesPrivacySinkEvidence
  let lifecycle: SSHProfilesPrivacySinkEvidence
}

private enum SSHProfilesExpectedAttachmentNames {
  static let panelStates = SSHProfilesAcceptanceRenderedState.allCases.flatMap { state in
    ["ssh-profiles-panel-\(state.rawValue)-min", "ssh-profiles-panel-\(state.rawValue)-ideal"]
  }
  static let all =
    panelStates + [
      "ssh-profiles-invalid-revision-delete-reimport",
      "ssh-profiles-unsafe-metadata-delete-reimport",
    ]
}

@MainActor
private final class SSHProfilesAcceptanceHarness {
  private let database: AppDatabase
  private let store = InMemorySSHProfileStore()

  /// Invalid rows the panel can show; their identifiers are privacy sentinels.
  private let invalidResults: [SSHProfileReadResult]

  init() throws {
    database = try StorageTestFixture.migratedDatabase()
    invalidResults = try [
      (SSHProfilesPrivacySentinels.eligibleInvalidID, [SSHProfileFieldReasonCode.emptyDisplayName]),
      (SSHProfilesPrivacySentinels.invalidRevisionID, [.invalidRevision]),
      (SSHProfilesPrivacySentinels.unsafeMetadataID, [.invalidSourceIdentity]),
    ].map { .invalid(try SSHProfileInvalidResult(profileID: $0, reasonCodes: $1)) }
    store.insert(profile: SSHProfilesPrivacySentinels.profile)
  }

  func exercise(
    attachImage: (NSImage, String) -> Void = { _, _ in }
  ) async throws -> SSHProfilesAcceptanceEvidence {
    let results = store.listProfiles() + invalidResults
    let renderingEvidence = try await renderAcceptanceStates(
      results: results, attachImage: attachImage)
    let privacyEvidence = try await capturePrivacyEvidence()
    return SSHProfilesAcceptanceEvidence(
      validProfileCount: results.count { if case .valid = $0 { true } else { false } },
      invalidProfileCount: results.count { if case .invalid = $0 { true } else { false } },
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
      attachmentNames: renderingEvidence.attachmentNames
    )
  }

  private func renderAcceptanceStates(
    results: [SSHProfileReadResult],
    attachImage: (NSImage, String) -> Void
  ) async throws -> SSHProfilesRenderingEvidence {
    let loadedRuntime = SSHProfileRuntimeStore(loadProfiles: { results })
    loadedRuntime.refresh()
    await loadedRuntime.waitForPendingLoadForTesting()
    let loadedSnapshot = try loadedSnapshot(from: loadedRuntime.snapshot)
    let loadedProjection = try XCTUnwrap(loadedRuntime.panelProjection)
    var rendered: [SSHProfilesAcceptanceRenderedState] = []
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
      state: SSHProfilesPanelState(query: "SSH_PROFILES_NO_RESULTS_SENTINEL"),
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

    let initialFailureRuntime = SSHProfileRuntimeStore { throw SSHProfilesAcceptanceFailure.loader }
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

    let sequence = SSHProfilesAcceptanceLoaderSequence([
      .success(results), .failure,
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
      payload: ["profile_id": .string(SSHProfilesPrivacySentinels.profile.id.uuidString)]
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
    attachmentNames += try renderSupplementalEvidence(results: results, attachImage: attachImage)
    return SSHProfilesRenderingEvidence(states: rendered, attachmentNames: attachmentNames)
  }

  private func render(
    state: SSHProfilesPanelState,
    snapshot: SSHProfilesRuntimeSnapshot,
    projection: SSHProfilesPanelProjection?,
    expecting expected: SSHProfilesAcceptanceRenderedState,
    into rendered: inout [SSHProfilesAcceptanceRenderedState],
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
              diagnosticCode: "ssh_profiles_acceptance_unavailable"
            )
          )
        },
        refresh: {}
      )
      #if IBUDO_COMPONENT_TESTS
        _ = panel.frame(width: width, height: 720)
      #else
        let name = "ssh-profiles-panel-\(expected.rawValue)-\(widthName)"
        let image = try hostedImage(
          panel.frame(width: width, height: 720), size: .init(width: width, height: 720))
        attachImage(image, name)
        attachmentNames.append(name)
      #endif
    }
    rendered.append(expected)
  }

  private func renderSupplementalEvidence(
    results: [SSHProfileReadResult],
    attachImage: (NSImage, String) -> Void
  ) throws -> [String] {
    let revisionSnapshot = try invalidOnlySnapshot(
      results: results,
      profileID: SSHProfilesPrivacySentinels.invalidRevisionID
    )
    let metadataSnapshot = try invalidOnlySnapshot(
      results: results,
      profileID: SSHProfilesPrivacySentinels.unsafeMetadataID
    )
    let revisionPanel = invalidOnlyPanel(snapshot: revisionSnapshot)
      .frame(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)
    let metadataPanel = invalidOnlyPanel(snapshot: metadataSnapshot)
      .frame(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)

    #if IBUDO_COMPONENT_TESTS
      _ = revisionPanel
      _ = metadataPanel
      return []
    #else
      let fixtures: [(String, NSImage)] = [
        (
          "ssh-profiles-invalid-revision-delete-reimport",
          try hostedImage(
            revisionPanel,
            size: NSSize(width: AppChromeStyle.rightSidebarIdealWidth, height: 720)
          )
        ),
        (
          "ssh-profiles-unsafe-metadata-delete-reimport",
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
    results: [SSHProfileReadResult],
    profileID: UUID
  ) throws -> SSHProfilesLoadedSnapshot {
    let result = try XCTUnwrap(
      results.first { result in
        guard case .invalid(let invalid) = result else { return false }
        return invalid.profileID == profileID
      }
    )
    guard case .invalid(let invalid) = result else { throw SSHProfilesAcceptanceFailure.loader }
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
            diagnosticCode: "ssh_profiles_acceptance_unavailable"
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
        throw SSHProfilesAcceptanceFailure.render
      }
      view.cacheDisplay(in: view.bounds, to: representation)
      let image = NSImage(size: view.bounds.size)
      image.addRepresentation(representation)
      return image
    }
  #endif

  private func capturePrivacyEvidence() async throws
    -> SSHProfilesPrivacyEvidence
  {
    let traceSink = SSHProfilesPrivacyTraceSink()
    let lifecycleRecorder = SSHProfilesPrivacyLifecycleRecorder()
    let traceRecorder = RuntimeTraceRecorder(lineSink: traceSink.record)
    let activityStore = InMemoryActivityEventSink()
    let store = store
    let invalidResults = invalidResults
    let profileRuntime = SSHProfileRuntimeStore(loadProfiles: {
      store.listProfiles() + invalidResults
    })
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: traceRecorder,
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { _ in true },
      sshProfileSearchRuntime: profileRuntime,
      sshProfileActions: .storeFixture(
        storage: store, runtime: profileRuntime, present: { _ in .unavailable }),
      sshCurrentProfileRead: store.profile(id:),
      sshProfileActionPresentation: { _ in .unavailable },
      recorder: lifecycleRecorder,
      workspaceTabIDGenerator: .deterministic(prefix: "ssh-profiles-privacy-tab"),
      defaultTerminalCWD: "/tmp/ibudo-ssh-profiles-privacy",
      workspaceIDGenerator: .deterministic(prefix: "ssh-profiles-privacy-workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    await profileRuntime.waitForPendingLoadForTesting()
    let context = runtime.currentActionContext(focusedWindowID: "ssh-profiles-privacy-window")

    let draft = SSHProfilesPrivacySentinels.draft
    let encodedDraft = try SSHProfileActionDraftPayload.encode(draft)
    let createRequest = ActionRequest(
      id: "ssh.create_profile",
      payload: ["draft": .string(encodedDraft)]
    )
    _ = try await dispatch(
      createRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    let updateRequest = ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(SSHProfilesPrivacySentinels.profile.id.uuidString),
        "expected_revision": .string(String(SSHProfilesPrivacySentinels.profile.profileRevision)),
        "draft": .string(encodedDraft),
      ]
    )
    _ = try await dispatch(
      updateRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    let staleUpdateRequest = ActionRequest(
      id: "ssh.update_profile",
      payload: [
        "profile_id": .string(SSHProfilesPrivacySentinels.profile.id.uuidString),
        "expected_revision": .string("1"),
        "draft": .string(encodedDraft),
      ]
    )
    let conflictPrompt = try await dispatch(
      staleUpdateRequest, context: context, runtime: runtime, recorder: lifecycleRecorder)
    guard case .requiresConfirmation = conflictPrompt else {
      throw SSHProfilesAcceptanceFailure.fixture
    }

    runtime.commandPaletteController.open(context: context)
    runtime.commandPaletteController.updateQuery(SSHProfilesPrivacySentinels.profile.displayName)
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    let traceLines = traceSink.lines
    let activityRecords = try activityStore.recent(limit: 100)
    let activityMessages = activityRecords.map { String(describing: $0) }
    let lifecycleMessages = lifecycleRecorder.events.map(\.message)
    return SSHProfilesPrivacyEvidence(
      trace: SSHProfilesPrivacySinkEvidence(
        recordCount: traceLines.count,
        diagnosticCodes: Self.traceDiagnosticCodes(traceLines),
        messages: traceLines,
        leaks: Self.leaks(in: traceLines)
      ),
      activity: SSHProfilesPrivacySinkEvidence(
        recordCount: activityRecords.count,
        diagnosticCodes: Set(activityRecords.compactMap(\.draft.diagnosticCode)),
        messages: activityMessages,
        leaks: Self.leaks(in: activityMessages)
      ),
      lifecycle: SSHProfilesPrivacySinkEvidence(
        recordCount: lifecycleMessages.count,
        diagnosticCodes: Set(
          lifecycleMessages.compactMap(Self.lifecycleDiagnosticCode)
        ),
        messages: lifecycleMessages,
        leaks: Self.leaks(in: lifecycleMessages)
      )
    )
  }

  static func leaks(
    in messages: [String],
    additionalSentinels: [String] = []
  ) -> [String] {
    (SSHProfilesPrivacySentinels.values + additionalSentinels).filter { sentinel in
      guard sentinel.range(of: #"\A-?[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil
      else { return messages.contains { $0.contains(sentinel) } }

      let escaped = NSRegularExpression.escapedPattern(for: sentinel)
      // A decimal point joins digits into one number, so `1.60208` and `60208.5` are not `60208`.
      let token = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9]|[0-9]\\.)\(escaped)(?![A-Za-z0-9]|\\.[0-9])")
      return messages.contains { message in
        token.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) != nil
      }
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
  ) async throws -> ActionDispatchResult {
    try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "ssh_profiles_privacy_acceptance",
      confirmation: confirmation,
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
    )
  }

  private func loadedSnapshot(
    from snapshot: SSHProfilesRuntimeSnapshot
  ) throws -> SSHProfilesLoadedSnapshot {
    guard case .loaded(let loaded) = snapshot else { throw SSHProfilesAcceptanceFailure.loader }
    return loaded
  }

}

private enum SSHProfilesAcceptanceFailure: Error {
  case fixture
  case loader
  case render
  case invalidDeletion
}

private final class SSHProfilesAcceptanceLoaderSequence: @unchecked Sendable {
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
      throw SSHProfilesAcceptanceFailure.loader
    }
  }
}

private final class SSHProfilesPrivacyTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] { lock.withLock { storedLines } }

  func record(_ line: String) {
    lock.withLock { storedLines.append(line) }
  }
}

private final class SSHProfilesPrivacyLifecycleRecorder: AppLifecycleRecording, @unchecked Sendable
{
  private let lock = NSLock()
  private var storedEvents: [LifecycleEvent] = []

  var events: [LifecycleEvent] { lock.withLock { storedEvents } }

  func record(_ event: LifecycleEvent) {
    lock.withLock { storedEvents.append(event) }
  }
}
