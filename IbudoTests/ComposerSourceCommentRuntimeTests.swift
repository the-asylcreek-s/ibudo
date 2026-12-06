import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class ComposerSourceCommentRuntimeTests: XCTestCase {
  func testPaneRuntimeAddUpdateDeleteUsesExactTabPaneAndPathAndRefreshes() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()

    let addResult = await fixture.actions.add(fixture.addRequest(commentText: "  explain this  "))

    XCTAssertEqual(addResult, .updated)
    let added = try XCTUnwrap(fixture.comments.first)
    XCTAssertEqual(added.commentText, "explain this")
    XCTAssertEqual(added.location, .ownerFile(fixture.location))
    XCTAssertEqual(added.lineRange, try ComposerSourceLineRange(startLine: 1, endLine: 2))
    XCTAssertEqual(added.selectedText, "first\nsecond")

    let edit = await fixture.actions.update(
        fixture.editRequest(id: added.id, commentText: "updated text"))
    XCTAssertEqual(edit, .updated)
    XCTAssertEqual(fixture.comments.first?.commentText, "updated text")
    XCTAssertEqual(fixture.comments.first?.selectedText, "first\nsecond")

    let removal = await fixture.actions.delete(fixture.deleteRequest(id: added.id))
    XCTAssertEqual(removal, .updated)
    XCTAssertTrue(fixture.comments.isEmpty)
    XCTAssertEqual(fixture.refreshCount, 3)
  }

  func testPaneRuntimeRejectsMissingAndStaleTargetsWithoutMutationOrRefresh() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let replacement = try LocalFileLocation(path: fixture.directory.path + "/Replacement.swift")
    let missingPaneRequest = FilePreviewSourceCommentAddRequest(
      workspaceTabID: fixture.tabID,
      paneContentID: "missing-pane",
      location: fixture.location,
      lineRange: try ComposerSourceLineRange(startLine: 1, endLine: 1),
      selectedText: "private source",
      commentText: "comment"
    )

    let staleAddition = await fixture.actions.add(
        fixture.addRequest(location: replacement, commentText: "stale path"))
    XCTAssertEqual(staleAddition, .stalePreview)
    let missingAddition = await fixture.actions.add(missingPaneRequest)
    XCTAssertEqual(missingAddition, .stalePreview)
    XCTAssertTrue(fixture.comments.isEmpty)
    XCTAssertEqual(fixture.refreshCount, 0)
    XCTAssertEqual(fixture.generatedIDCount, 0)
  }

  func testPaneRuntimeRejectsAddUpdateDeleteAfterPaneReplacement() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "original"))
    XCTAssertEqual(addition, .updated)
    let comment = try XCTUnwrap(fixture.comments.first)
    try fixture.replacePreviewLocation(
      LocalFileLocation(path: fixture.directory.path + "/Replacement.swift")
    )

    let staleAddition = await fixture.actions.add(fixture.addRequest(commentText: "stale add"))
    XCTAssertEqual(staleAddition, .stalePreview)
    let staleEdit = await fixture.actions.update(fixture.editRequest(id: comment.id, commentText: "stale edit"))
    XCTAssertEqual(staleEdit, .stalePreview)
    let staleRemoval = await fixture.actions.delete(fixture.deleteRequest(id: comment.id))
    XCTAssertEqual(staleRemoval, .stalePreview)
    XCTAssertEqual(fixture.comments, [comment])
    XCTAssertEqual(fixture.generatedIDCount, 1)
    XCTAssertEqual(fixture.refreshCount, 1)
  }

  func testPaneRuntimeWhitespaceValidationDoesNotMutateOrRefresh() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()

    let staleAddition = await fixture.actions.add(fixture.addRequest(commentText: " \n "))
    XCTAssertEqual(staleAddition, .invalidComment)
    XCTAssertTrue(fixture.comments.isEmpty)
    XCTAssertEqual(fixture.refreshCount, 0)
  }

  func testPaneRuntimeRoutineMutationsDoNotRecordActivityOrTraceContent() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let activityCount = try fixture.activityStore.recent(limit: 100).count
    let traceCount = fixture.traceLines.values.count
    let persistenceCount = fixture.persistenceScheduleCount

    let addition = await fixture.actions.add(
        fixture.addRequest(commentText: "private comment"))
    XCTAssertEqual(addition, .updated)

    XCTAssertEqual(try fixture.activityStore.recent(limit: 100).count, activityCount)
    XCTAssertEqual(fixture.traceLines.values.count, traceCount)
    XCTAssertEqual(fixture.persistenceScheduleCount, persistenceCount)
    XCTAssertFalse(fixture.traceLines.values.joined().contains("private comment"))
    XCTAssertFalse(fixture.traceLines.values.joined().contains("first\nsecond"))
  }

  func testPaneProjectionsShareSameTabPathCommentsAndIsolateOtherTab() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let sameTabPane = try fixture.addSamePathPane()
    let other = try fixture.addOtherTabSamePathPane()
    let initial = [
      fixture.projection.composerProjection(for: fixture.tabID),
      fixture.projection.composerProjection(for: fixture.tabID),
      fixture.projection.composerProjection(for: other.tabID),
    ]
    XCTAssertTrue(initial.allSatisfy { $0?.composerDraft.sourceComments.isEmpty == true })

    let addition = await fixture.actions.add(fixture.addRequest(commentText: "shared marker"))
    XCTAssertEqual(addition, .updated)
    XCTAssertEqual(
      fixture.projection.composerProjection(for: fixture.tabID)?.composerDraft.sourceComments.count,
      1
    )
    XCTAssertEqual(
      fixture.projection.composerProjection(for: fixture.tabID)?.composerDraft.sourceComments.count,
      1
    )
    XCTAssertTrue(
      fixture.projection.composerProjection(for: other.tabID)?.composerDraft.sourceComments.isEmpty
        == true
    )
    XCTAssertNotEqual(sameTabPane.id, fixture.paneID)
    XCTAssertNotEqual(other.pane.id, fixture.paneID)
    XCTAssertEqual(fixture.refreshCount, 1)
  }

  func testNativeRemoveAllClearsCommentsAndSendErrorThenRefreshesAfterUpdated() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "remove me"))
    XCTAssertEqual(addition, .updated)
    _ = store.updateComposerDraftBody("preserve body", for: fixture.tabID)
    var presentation = try XCTUnwrap(
      store.tabs.first(where: { $0.id == fixture.tabID })?.composerState.presentation)
    presentation.isVisible = true
    presentation.drawerState = .expanded
    presentation.sendError = .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
    _ = store.updateComposerPresentation(presentation, for: fixture.tabID)
    var refreshCount = 0

    removeAllNativeWorkspaceTabComposerSourceComments(
      requestedTabID: fixture.tabID,
      detachedTabID: fixture.tabID,
      store: store,
      refresh: { refreshCount += 1 }
    )

    let state = try XCTUnwrap(
      store.tabs.first(where: { $0.id == fixture.tabID })?.composerState)
    presentation.sendError = nil
    XCTAssertEqual(state.composerDraft.bodyText, "preserve body")
    XCTAssertTrue(state.composerDraft.sourceComments.isEmpty)
    XCTAssertEqual(state.presentation, presentation)
    XCTAssertEqual(refreshCount, 1)
  }

  func testMainWindowRemoveAllClearsSendErrorAndRefreshesComposerAndMarkers() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "main comment"))
    XCTAssertEqual(addition, .updated)
    XCTAssertEqual(
      store.updateComposerDraftBody("preserve body", for: fixture.tabID), .updated(fixture.tabID))
    let presentation = ComposerPresentationState(
      isVisible: true,
      drawerState: .expanded,
      sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed),
      focusRequestNonce: 11
    )
    XCTAssertEqual(
      store.updateComposerPresentation(presentation, for: fixture.tabID), .updated(fixture.tabID))
    let beforeProjection = try XCTUnwrap(fixture.projection.composerProjection(for: fixture.tabID))
    XCTAssertEqual(
      fixture.markerView(projection: beforeProjection).sourceCommentMarkersForTesting.count, 1)
    let activityCount = try fixture.activityStore.recent(limit: 100).count
    let traceCount = fixture.traceLines.values.count
    let persistenceCount = fixture.persistenceScheduleCount
    var refreshCount = 0

    removeAllMainWorkspaceTabComposerSourceComments(
      fixture.tabID,
      runtime: fixture.runtime,
      refresh: {
        refreshCount += 1
        fixture.projection.refresh()
      }
    )

    let state = try XCTUnwrap(store.tabs.first(where: { $0.id == fixture.tabID })?.composerState)
    var expectedPresentation = presentation
    expectedPresentation.sendError = nil
    XCTAssertEqual(state.composerDraft.bodyText, "preserve body")
    XCTAssertTrue(state.composerDraft.sourceComments.isEmpty)
    XCTAssertEqual(state.presentation, expectedPresentation)
    let refreshedProjection = try XCTUnwrap(
      fixture.projection.composerProjection(for: fixture.tabID))
    XCTAssertTrue(AppShellComposerModel(projection: refreshedProjection).sourceCommentRows.isEmpty)
    XCTAssertTrue(
      fixture.markerView(projection: refreshedProjection).sourceCommentMarkersForTesting.isEmpty)
    XCTAssertEqual(refreshCount, 1)
    XCTAssertEqual(try fixture.activityStore.recent(limit: 100).count, activityCount)
    XCTAssertEqual(fixture.traceLines.values.count, traceCount)
    XCTAssertEqual(fixture.persistenceScheduleCount, persistenceCount)
  }

  func testDetachedRemoveAllNeverFallsBackToMainSelectedTab() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "detached"))
    XCTAssertEqual(addition, .updated)
    let other = try fixture.addOtherTabSamePathPane()
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    _ = store.addComposerSourceComment(try Self.comment(), for: other.tabID)
    var refreshCount = 0

    removeAllNativeWorkspaceTabComposerSourceComments(
      requestedTabID: other.tabID,
      detachedTabID: fixture.tabID,
      store: store,
      refresh: { refreshCount += 1 }
    )

    XCTAssertEqual(fixture.comments.count, 1)
    XCTAssertEqual(
      store.tabs.first(where: { $0.id == other.tabID })?.composerState.composerDraft.sourceComments
        .count,
      1
    )
    XCTAssertEqual(refreshCount, 0)
  }

  func testRenderedComposerModelsSwitchExactMainAndDetachedTabRows() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "main row"))
    XCTAssertEqual(addition, .updated)
    let other = try fixture.addOtherTabSamePathPane()
    let store = try XCTUnwrap(fixture.runtime.tabStore(containing: fixture.tabID))
    let detachedComment = try ComposerSourceComment(
      id: ComposerSourceCommentID("detached-comment"),
      location: fixture.location,
      lineRange: ComposerSourceLineRange(startLine: 2, endLine: 2),
      selectedText: "second",
      commentText: "detached row"
    )
    XCTAssertEqual(
      store.addComposerSourceComment(detachedComment, for: other.tabID), .updated(other.tabID))
    fixture.projection.refresh()

    let main = try XCTUnwrap(fixture.projection.composerProjection(for: fixture.tabID))
    let detached = try XCTUnwrap(fixture.projection.composerProjection(for: other.tabID))
    XCTAssertEqual(
      AppShellComposerModel(projection: main).sourceCommentRows.map(\.commentText), ["main row"])
    XCTAssertEqual(
      AppShellComposerModel(projection: detached).sourceCommentRows.map(\.commentText),
      ["detached row"]
    )
    XCTAssertEqual(main.workspaceTabID, fixture.tabID)
    XCTAssertEqual(detached.workspaceTabID, other.tabID)
  }

  func testStaleDetachedRemoveAllDoesNotMutateOrRefresh() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let addition = await fixture.actions.add(fixture.addRequest(commentText: "preserve"))
    XCTAssertEqual(addition, .updated)
    var refreshCount = 0

    removeAllNativeWorkspaceTabComposerSourceComments(
      requestedTabID: fixture.tabID,
      detachedTabID: fixture.tabID,
      store: nil,
      refresh: { refreshCount += 1 }
    )

    XCTAssertEqual(fixture.comments.count, 1)
    XCTAssertEqual(refreshCount, 0)
  }

  func testCommentsOnlySendPastesExactTextClearsDraftAndRestoresFocus() throws {
    let comment = try Self.comment()
    let draft = ComposerDraft(sourceComments: [comment])
    let harness = try ComposerRuntimeHarness(draft: draft)

    let result = harness.send()

    XCTAssertEqual(result, Self.success("composer.send"))
    XCTAssertEqual(
      harness.pasteboard.writtenStrings,
      ["Comments:\n- /repo/Sources/App.swift:L7-L9\n  trace privacy sentinel comment"]
    )
    XCTAssertEqual(harness.currentDraft, ComposerDraft())
    XCTAssertTrue(harness.sendFailureMessages.isEmpty)
    XCTAssertFalse(harness.currentPresentation.isVisible)
    XCTAssertNil(harness.currentPresentation.sendError)
    XCTAssertEqual(harness.focusedPaneIDs, [harness.paneID])
    XCTAssertGreaterThanOrEqual(harness.refreshCount, 2)
    harness.assertPrivateValuesAbsentFromTraces(draft: draft)
    XCTAssertTrue(harness.traceText.contains(#""comment.count":1"#))
    XCTAssertTrue(harness.traceText.contains(#""target.pane_kind":"terminal""#))
    XCTAssertTrue(harness.traceText.contains(#""result":"succeeded""#))
  }

  func testSendClearsDeliveredDraftWhenPasteboardRestoreFails() throws {
    let draft = ComposerDraft(bodyText: "deliver once", sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft)
    harness.pasteboard.restoreSucceeds = false
    XCTAssertEqual(harness.send(), Self.success("composer.send"))
    XCTAssertEqual(harness.currentDraft, ComposerDraft())
    XCTAssertEqual(harness.pasteboard.writtenStrings, [draft.renderableText])
  }

  func testMixedSendPastesExactRenderedTextWithoutReturn() throws {
    let draft = ComposerDraft(bodyText: "run tests", sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft)

    XCTAssertEqual(harness.send(), Self.success("composer.send"))
    XCTAssertEqual(harness.pasteboard.writtenStrings, [draft.renderableText])
    XCTAssertFalse(try XCTUnwrap(harness.pasteboard.writtenStrings.first).hasSuffix("\n"))
    harness.assertPrivateValuesAbsentFromTraces(draft: draft)
  }

  func testFailedDeliveryPreservesCompleteDraftAndItemIdentity() throws {
    let draft = ComposerDraft(bodyText: "deploy", sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft, pasteSucceeds: false)

    let result = harness.send()

    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed delivery")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "terminal_paste_binding_failed")
    XCTAssertEqual(harness.sendFailureMessages.count, 1)
    XCTAssertFalse(harness.currentPresentation.isVisible)
    XCTAssertEqual(harness.currentDraft, draft)
    XCTAssertEqual(harness.currentDraft.sourceComments.map(\.id), draft.sourceComments.map(\.id))
    XCTAssertTrue(harness.focusedPaneIDs.isEmpty)
    XCTAssertEqual(
      harness.currentPresentation.sendError,
      .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
    )
  }

  func testSuccessPreservesEveryNewerDraftMutation() throws {
    for mutation in RuntimeDraftMutation.allCases {
      let draft = ComposerDraft(bodyText: "deploy", sourceComments: [try Self.comment()])
      let harness = try ComposerRuntimeHarness(draft: draft)
      let expected = try mutation.applying(to: draft)
      harness.adapter.onPaste = { try! harness.apply(mutation) }

      XCTAssertEqual(harness.send(), Self.success("composer.send"), mutation.rawValue)
      XCTAssertEqual(harness.currentDraft, expected, mutation.rawValue)
      XCTAssertEqual(harness.focusedPaneIDs, [harness.paneID], mutation.rawValue)
    }
  }

  func testClearActionRemovesBodyAndComments() throws {
    let harness = try ComposerRuntimeHarness(
      draft: ComposerDraft(bodyText: "clear me", sourceComments: [try Self.comment()])
    )

    XCTAssertEqual(harness.clear(), Self.success("composer.clear"))
    XCTAssertEqual(harness.currentDraft, ComposerDraft())
  }

  func testUnavailableTraceIncludesOnlyBoundedCommentCountAndMetadata() throws {
    let draft = ComposerDraft(sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft)
    let unavailable = ActionUnavailable(
      reason: "Composer target is unavailable.",
      diagnosticCode: ComposerTargetUnavailableReason.noTerminalLikeTarget.rawValue
    )

    ComposerActionHandlers.handleSendAvailabilityRejection(
      request: ActionRequest(id: "composer.send"),
      context: harness.context,
      unavailable: unavailable,
      storeProvider: { harness.store },
      runtimeTraceRecorder: harness.traceRecorder,
      refreshActionProjection: { harness.refreshCount += 1 },
      notifySendFailure: { harness.sendFailureMessages.append($0) }
    )

    XCTAssertTrue(harness.traceText.contains(#""comment.count":1"#))
    XCTAssertTrue(harness.traceText.contains(#""result":"unavailable""#))
    XCTAssertTrue(harness.traceText.contains(#""diagnostic.code":"no_terminal_like_target""#))
    XCTAssertEqual(harness.sendFailureMessages.count, 1)
    XCTAssertFalse(harness.currentPresentation.isVisible)
    harness.assertPrivateValuesAbsentFromTraces(draft: draft)
  }

  func testExplicitMissingTabContextDoesNotFallBackToSelectedTab() throws {
    let draft = ComposerDraft(
      bodyText: "selected replacement draft", sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft, rejectExplicitContextStore: true)
    let staleContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "closed-tab", index: 0, title: "Closed")
    )

    for actionID: ActionID in [
      "composer.send", "composer.clear", "composer.toggle", "composer.expand", "composer.compact",
    ] {
      guard case .unavailable(let unavailable) = harness.dispatch(actionID, context: staleContext)
      else {
        return XCTFail("Expected \(actionID) to reject a stale explicit tab")
      }
      XCTAssertEqual(unavailable.diagnosticCode, "no_workspace_tab", actionID.rawValue)
    }

    XCTAssertTrue(harness.pasteboard.writtenStrings.isEmpty)
    XCTAssertEqual(harness.currentDraft, draft)
    XCTAssertEqual(
      harness.currentPresentation,
      ComposerPresentationState(
        isVisible: false,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning)
      )
    )
  }

  func testFailedProductionDispatchOmitsComposerActivityAndPrivateContext() throws {
    let draft = ComposerDraft(
      bodyText: "private body sentinel", sourceComments: [try Self.comment()])
    let harness = try ComposerRuntimeHarness(draft: draft, pasteSucceeds: false)
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = ComposerRuntimeLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: harness.traceRecorder,
      copyToPasteboard: { _ in },
      recorder: recorder
    )
    let privateContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: harness.tabID, index: 0, title: "private tab"),
      deliveryTargetPane: PaneActionContext(
        id: harness.paneID,
        index: 0,
        kind: .terminal,
        title: "private pane title sentinel",
        localCWD: "/Users/private/cwd-sentinel",
        remoteCWD: "/remote/private-context-sentinel"
      ),
      repo: RepoActionContext(root: "/Users/private/repo-path-sentinel")
    )
    harness.traceLines.removeAll()

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "composer.send"),
      context: privateContext,
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: harness.traceRecorder,
        recorder: recorder,
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext,
            runtimeTraceRecorder: harness.traceRecorder,
            recorder: recorder
          )
        }
      ),
      perform: harness.send
    )

    guard case .failed = result else {
      return XCTFail("Expected failed composer delivery")
    }
    XCTAssertTrue(try runtime.activityEventStore.recent(limit: 10).isEmpty)
    XCTAssertTrue(harness.traceText.contains(#""comment.count":1"#))
    XCTAssertTrue(harness.traceText.contains(#""result":"failed""#))
    XCTAssertTrue(
      harness.traceText.contains(#""diagnostic.code":"terminal_paste_binding_failed""#)
    )
    for forbidden in [
      draft.bodyText,
      try XCTUnwrap(draft.sourceComments.first?.commentText),
      try XCTUnwrap(draft.sourceComments.first?.selectedText),
      "private pane title sentinel",
      "/Users/private/cwd-sentinel",
      "/remote/private-context-sentinel",
      "/Users/private/repo-path-sentinel",
    ] {
      XCTAssertFalse(harness.traceText.contains(forbidden), forbidden)
    }
    for forbiddenField in [
      "paneTitle", "pane.title", "cwd", "repoPath", "repo_path", "remoteContext",
    ] {
      XCTAssertFalse(harness.traceText.contains(forbiddenField), forbiddenField)
    }

    harness.traceLines.removeAll()
    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "terminal.clear"),
      context: privateContext,
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: harness.traceRecorder,
        recorder: recorder,
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext,
            runtimeTraceRecorder: harness.traceRecorder,
            recorder: recorder
          )
        }
      ),
      perform: {
        .unavailable(ActionUnavailable(reason: "Missing terminal", diagnosticCode: "missing"))
      }
    )
    let activity = try XCTUnwrap(runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(activity.actionID, "terminal.clear")
    XCTAssertTrue(harness.traceText.contains(#""name":"action.dispatch""#))
  }

  private static func comment() throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID("comment-runtime-sentinel"),
      location: LocalFileLocation(
        path: "/repo/Sources/App.swift",
        rootPath: "/repo"
      ),
      lineRange: ComposerSourceLineRange(startLine: 7, endLine: 9),
      selectedText: "selected source privacy sentinel",
      commentText: "trace privacy sentinel comment"
    )
  }

  private static func success(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }
}

@MainActor
final class FilePreviewCommentRuntimeFixture {
  let directory: URL
  let location: LocalFileLocation
  let runtime: IbudoRuntime
  let activityStore: ActivityEventStore
  let traceLines: ComposerRuntimeTraceLines
  let tabID: WorkspaceTabID
  let paneID: PaneContentID
  let actions: FilePreviewSourceCommentActions
  let projection: WorkspaceTabActionContextProjection
  let runtimeBridge: FilePreviewSourceCommentRuntimeBridge
  private let refreshCounter: FilePreviewCommentRefreshCounter
  private let generatedIDCounter: FilePreviewCommentGeneratedIDCounter
  private let persistenceScheduler: FilePreviewCommentPersistenceScheduler

  init() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-source-comment-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("Source.swift")
    try "first\nsecond".write(to: file, atomically: true, encoding: .utf8)
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: database)
    let traceLines = ComposerRuntimeTraceLines()
    let refreshCounter = FilePreviewCommentRefreshCounter()
    let generatedIDCounter = FilePreviewCommentGeneratedIDCounter()
    let persistenceScheduler = FilePreviewCommentPersistenceScheduler()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.append),
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: persistenceScheduler,
      defaultTerminalCWD: directory.path,
      workspaceProjectionInvalidationObserver: { refreshCounter.count += 1 }
    )
    let location = try LocalFileLocation(path: file.path, rootPath: directory.path)
    let result = try await runtime.dispatchPreviewOpen(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(file.path)]),
      context: runtime.currentActionContext()
    )
    guard case .succeeded = result,
      let tab = runtime.workspaceTabStore.selectedTab,
      let pane = tab.paneContents.last(where: { $0.kind == .filePreview })
    else {
      throw FilePreviewCommentRuntimeFixtureError.previewUnavailable
    }
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: { runtime.tabStore(containing: $0) }
    )
    let runtimeBridge = FilePreviewSourceCommentRuntimeBridge(
      workspaceStore: runtime.workspaceStore,
      refreshWorkspaceProjection: { refreshCounter.count += 1 },
      sourceCommentIDGenerator: {
        generatedIDCounter.count += 1
        return ComposerSourceCommentID("generated-\(generatedIDCounter.count)")
      }
    )
    self.directory = directory
    self.location = location
    self.runtime = runtime
    self.activityStore = activityStore
    self.traceLines = traceLines
    self.tabID = tab.id
    self.paneID = pane.id
    self.actions = runtimeBridge.actions
    self.projection = projection
    self.runtimeBridge = runtimeBridge
    self.refreshCounter = refreshCounter
    self.generatedIDCounter = generatedIDCounter
    self.persistenceScheduler = persistenceScheduler
    XCTAssertEqual(projection.composerProjection(for: tab.id)?.workspaceTabID, tab.id)
    refreshCounter.count = 0
    traceLines.removeAll()
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
  }

  var comments: [ComposerSourceComment] {
    runtime.workspaceTabStore.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments ?? []
  }

  var refreshCount: Int { refreshCounter.count }
  var generatedIDCount: Int { generatedIDCounter.count }
  var persistenceScheduleCount: Int { persistenceScheduler.count }

  func markerView(projection: WorkspaceTabComposerProjection) -> FilePreviewPaneView {
    let pane =
      runtime.workspaceTabStore.tabs.first(where: { $0.id == tabID })?.paneContents.first {
        $0.id == paneID
      }
      ?? PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .filePreview,
        fallbackTitle: "Source"
      )
    let request = PaneContentRenderRequest(
      workspaceTabID: tabID,
      paneContentID: paneID,
      displayIndex: pane.displayIndex,
      title: pane.effectiveTitle,
      kind: pane.kind,
      paneContent: pane,
      isKeyboardFocused: false
    )
    return FilePreviewPaneView(
      request: request,
      state: .ready(.text(FilePreviewTextContent(text: "first\nsecond"))),
      composerProjection: projection,
      dispatch: { _ in
        .unavailable(ActionUnavailable(reason: "unused", diagnosticCode: "unused"))
      }
    )
  }

  func addRequest(
    location: LocalFileLocation? = nil,
    commentText: String
  ) -> FilePreviewSourceCommentAddRequest {
    FilePreviewSourceCommentAddRequest(
      workspaceTabID: tabID,
      paneContentID: paneID,
      location: location ?? self.location,
      lineRange: try! ComposerSourceLineRange(startLine: 1, endLine: 2),
      selectedText: "first\nsecond",
      commentText: commentText
    )
  }

  func editRequest(
    id: ComposerSourceCommentID,
    commentText: String
  ) -> FilePreviewSourceCommentEditRequest {
    FilePreviewSourceCommentEditRequest(
      workspaceTabID: tabID,
      paneContentID: paneID,
      location: location,
      commentID: id,
      commentText: commentText
    )
  }

  func deleteRequest(id: ComposerSourceCommentID) -> FilePreviewSourceCommentDeleteRequest {
    FilePreviewSourceCommentDeleteRequest(
      workspaceTabID: tabID,
      paneContentID: paneID,
      location: location,
      commentID: id
    )
  }

  func addSamePathPane() throws -> PaneContentRecord {
    let store = try XCTUnwrap(runtime.tabStore(containing: tabID))
    guard case .created(let terminalID) = store.createLocalTerminalPane(in: tabID),
      let terminal = store.tabs.first(where: { $0.id == tabID })?.paneContents.first(where: {
        $0.id == terminalID
      })
    else {
      throw FilePreviewCommentRuntimeFixtureError.previewUnavailable
    }
    let pane = PaneContentRecord(
      id: terminalID,
      displayIndex: terminal.displayIndex,
      kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: location),
      fallbackTitle: "Same source"
    )
    guard case .replaced = store.replacePaneContent(terminalID, with: pane, in: tabID) else {
      throw FilePreviewCommentRuntimeFixtureError.previewUnavailable
    }
    return pane
  }

  func replacePreviewLocation(_ replacement: LocalFileLocation) throws {
    let store = try XCTUnwrap(runtime.tabStore(containing: tabID))
    let current = try XCTUnwrap(
      store.tabs.first(where: { $0.id == tabID })?.paneContents.first(where: { $0.id == paneID })
    )
    let pane = PaneContentRecord(
      id: paneID,
      displayIndex: current.displayIndex,
      kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: replacement),
      fallbackTitle: "Replacement"
    )
    guard case .replaced = store.replacePaneContent(paneID, with: pane, in: tabID) else {
      throw FilePreviewCommentRuntimeFixtureError.previewUnavailable
    }
  }

  func addOtherTabSamePathPane() throws -> (tabID: WorkspaceTabID, pane: PaneContentRecord) {
    let store = try XCTUnwrap(runtime.tabStore(containing: tabID))
    guard case .created(let otherTabID) = store.createTab(),
      case .created(let paneID) = store.createOrFocusLocalFilePreviewPane(
        location: location,
        in: otherTabID
      ),
      let pane = store.tabs.first(where: { $0.id == otherTabID })?.paneContents.first(where: {
        $0.id == paneID
      })
    else {
      throw FilePreviewCommentRuntimeFixtureError.previewUnavailable
    }
    return (otherTabID, pane)
  }

}

@MainActor
private final class FilePreviewCommentRefreshCounter {
  var count = 0
}

@MainActor
private final class FilePreviewCommentGeneratedIDCounter {
  var count = 0
}

@MainActor
private final class FilePreviewCommentPersistenceScheduler: SessionPersistenceScheduling {
  private(set) var count = 0

  func schedule(
    after _: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork {
    count += 1
    return FilePreviewCommentPersistenceWork()
  }
}

@MainActor
private final class FilePreviewCommentPersistenceWork: SessionPersistenceScheduledWork {
  func cancel() {}
}

private enum FilePreviewCommentRuntimeFixtureError: Error {
  case previewUnavailable
}

@MainActor
private final class ComposerRuntimeHarness: @unchecked Sendable {
  let store: WorkspaceTabStore
  let adapter: ComposerRuntimeTerminalAdapter
  let pasteboard = ComposerRuntimePasteboard()
  let traceLines = ComposerRuntimeTraceLines()
  let tabID: WorkspaceTabID
  let paneID: PaneContentID
  let context: ActionContextSnapshot
  lazy var traceRecorder = RuntimeTraceRecorder(lineSink: traceLines.append)
  private var handlers: ComposerActionHandlers?
  var focusedPaneIDs: [PaneContentID] = []
  var refreshCount = 0
  var sendFailureMessages: [String] = []

  init(
    draft: ComposerDraft,
    pasteSucceeds: Bool = true,
    rejectExplicitContextStore: Bool = false
  ) throws {
    store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )
    tabID = store.selectedTabID
    paneID = try XCTUnwrap(store.selectedTab?.paneContents.first?.id)
    _ = store.clearComposerDraft(for: tabID)
    _ = store.updateComposerDraftBody(draft.bodyText, for: tabID)
    for comment in draft.sourceComments {
      _ = store.addComposerSourceComment(comment, for: tabID)
    }
    var presentation = try XCTUnwrap(store.selectedTab?.composerState.presentation)
    presentation.isVisible = false
    presentation.sendError = .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning)
    _ = store.updateComposerPresentation(presentation, for: tabID)

    adapter = ComposerRuntimeTerminalAdapter(pasteSucceeds: pasteSucceeds)
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tabID,
        paneContentID: paneID,
        paneIndex: 0,
        requestedCWD: "/repo"
      )
    )
    context = store.actionContext(tabID: tabID)
    let contextStoreProvider: WorkspaceTabStoreForActionContextProvider?
    if rejectExplicitContextStore {
      contextStoreProvider = { _ in nil }
    } else {
      contextStoreProvider = nil
    }
    handlers = ComposerActionHandlers.storeBacked(
      storeProvider: { self.store },
      storeProviderForContext: contextStoreProvider,
      storeProviderForTabID: { $0 == self.tabID ? self.store : nil },
      terminalRuntimeRegistry: registry,
      runtimeTraceRecorder: traceRecorder,
      refreshActionProjection: { [weak self] in self?.refreshCount += 1 },
      notifySendFailure: { [weak self] in self?.sendFailureMessages.append($0) },
      claimComposerFocus: { _, _, _ in nil },
      finishComposerFocusRestoration: { _, _, _ in false },
      focusPaneKeyboardOwner: { [weak self] _, paneID, _, _ in
        self?.focusedPaneIDs.append(paneID)
        return Self.success("pane.focus")
      }
    )
  }

  var currentDraft: ComposerDraft {
    store.selectedTabComposerState?.composerDraft ?? ComposerDraft()
  }

  var currentPresentation: ComposerPresentationState {
    store.selectedTabComposerState?.presentation ?? ComposerPresentationState()
  }

  var traceText: String {
    traceLines.values.joined(separator: "\n")
  }

  func send() -> ActionDispatchResult {
    handlers!.send(ActionRequest(id: "composer.send"), context, .none)
  }

  func clear() -> ActionDispatchResult {
    handlers!.clear(ActionRequest(id: "composer.clear"), context, .none)
  }

  func dispatch(_ actionID: ActionID, context: ActionContextSnapshot) -> ActionDispatchResult {
    let request = ActionRequest(id: actionID)
    switch actionID.rawValue {
    case "composer.send":
      return handlers!.send(request, context, .none)
    case "composer.clear":
      return handlers!.clear(request, context, .none)
    case "composer.toggle":
      return handlers!.toggle(request, context, .none)
    case "composer.expand":
      return handlers!.expand(request, context, .none)
    case "composer.compact":
      return handlers!.compact(request, context, .none)
    default:
      return .unavailable(
        ActionUnavailable(reason: "Unknown test action.", diagnosticCode: "unknown")
      )
    }
  }

  func apply(_ mutation: RuntimeDraftMutation) throws {
    switch mutation {
    case .body:
      _ = store.updateComposerDraftBody("new body", for: tabID)
    case .addComment:
      _ = store.addComposerSourceComment(try RuntimeDraftMutation.newComment(), for: tabID)
    case .updateComment:
      _ = store.updateComposerSourceComment(
        try XCTUnwrap(currentDraft.sourceComments.first?.id),
        commentText: "updated",
        for: tabID
      )
    case .deleteComment:
      _ = store.removeComposerSourceComment(
        try XCTUnwrap(currentDraft.sourceComments.first?.id),
        for: tabID
      )
    case .removeAllComments:
      _ = store.removeAllComposerSourceComments(for: tabID)
    }
  }

  func assertPrivateValuesAbsentFromTraces(draft: ComposerDraft) {
    for value in [
      draft.bodyText,
      draft.sourceComments.first?.commentText ?? "",
      draft.sourceComments.first?.selectedText ?? "",
      draft.sourceComments.first?.location.path ?? "",
    ] where !value.isEmpty {
      XCTAssertFalse(traceText.contains(value), value)
    }
  }

  private static func success(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }
}

@MainActor
private final class ComposerRuntimeTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  private let pasteSucceeds: Bool
  var onPaste: (() -> Void)?

  init(pasteSucceeds: Bool) {
    self.pasteSucceeds = pasteSucceeds
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }

  func pasteFromClipboard(to _: PaneContentID) -> Bool {
    onPaste?()
    return pasteSucceeds
  }
}

@MainActor
private final class ComposerRuntimePasteboard: TerminalPasteboard {
  private(set) var writtenStrings: [String] = []
  var restoreSucceeds = true

  func snapshot() -> TerminalPasteboardSnapshot? { TerminalPasteboardSnapshot(string: "before") }
  func canRestore(_: TerminalPasteboardSnapshot) -> Bool { true }
  func writeString(_ string: String) -> Bool {
    writtenStrings.append(string)
    return true
  }
  func restore(_: TerminalPasteboardSnapshot) -> Bool { restoreSucceeds }
}
