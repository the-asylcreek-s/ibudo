import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import XCTest
@testable import IbudoAppShell

@MainActor
final class ComposerPaletteRuntimeTests: XCTestCase {
  func testComposerPaletteRefreshesCapturedDraftAndKeepsDrawerHidden() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(), runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
      copyToPasteboard: { _ in })
    let store = runtime.selectedWorkspaceTabStore
    let tabID = store.selectedTabID
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let palette = runtime.commandPaletteController
    palette.open(context: context)
    palette.updateQuery("palette sentinel")
    await palette.waitForPendingSearchForTesting()
    for _ in 0..<5 { await Task.yield() }
    XCTAssertTrue(palette.results.sections.flatMap(\.rows).isEmpty)
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("palette-comment"),
      location: LocalFileLocation(path: "/not-present/private.swift", rootPath: "/not-present"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 2),
      selectedText: "private selected text", commentText: "palette sentinel")
    _ = store.addComposerSourceComment(comment, for: tabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.results.sections.flatMap(\.rows).map(\.title), ["palette sentinel"])
    _ = store.removeComposerSourceComment(comment.id, for: tabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.results.sections.flatMap(\.rows).isEmpty)
    palette.updateQuery("Composer")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.copy" })
    _ = store.updateComposerDraftBody("body sentinel", for: tabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.copy" })
    XCTAssertTrue(palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.send" })
    _ = store.clearComposerDraft(for: tabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.copy" })
    XCTAssertEqual(palette.openedContext?.workspaceTab?.id, tabID)
    XCTAssertFalse(try XCTUnwrap(store.selectedTab).composerState.presentation.isVisible)
    palette.close()
  }

  func testCommentsScopeRowAppearsOnceADraftCommentExists() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(), copyToPasteboard: { _ in })
    let store = runtime.selectedWorkspaceTabStore
    let tabID = store.selectedTabID
    let palette = runtime.commandPaletteController
    func hasCommentsScopeRow() -> Bool { palette.flatRows.contains { $0.id == "scope:comments" } }
    palette.open(context: runtime.currentActionContext(focusedWindowID: "window-1"))
    palette.updateQuery("comm")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(hasCommentsScopeRow())

    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("scope-comment"),
      location: LocalFileLocation(path: "/not-present/file.swift", rootPath: "/not-present"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 2),
      selectedText: "text", commentText: "note")
    _ = store.addComposerSourceComment(comment, for: tabID)
    for _ in 0..<5 { await Task.yield() }
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(hasCommentsScopeRow())
  }

  func testComposerPaletteCapturesMutationsImmediatelyAfterOpenAndReopen() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(), copyToPasteboard: { _ in })
    let store = runtime.selectedWorkspaceTabStore
    let firstTabID = store.selectedTabID
    let palette = runtime.commandPaletteController
    for iteration in 0..<3 {
      if iteration == 2 { _ = store.createTab() }
      let tabID = store.selectedTabID
      _ = store.clearComposerDraft(for: tabID)
      palette.open(context: runtime.currentActionContext(focusedWindowID: nil))
      palette.updateQuery("Copy Composer")
      // Deliberately mutate before the observation registration task can run.
      _ = store.updateComposerDraftBody("arrived immediately", for: tabID)
      for _ in 0..<5 { await Task.yield() }
      await palette.waitForPendingSearchForTesting()
      XCTAssertTrue(palette.results.sections.flatMap(\.rows).contains { $0.actionID == "composer.copy" })
      XCTAssertEqual(palette.openedContext?.workspaceTab?.id, tabID)
      if iteration == 2 { XCTAssertNotEqual(tabID, firstTabID) }
      palette.close()
      for _ in 0..<5 { await Task.yield() }
    }
  }

  func testComposerCommentLocalOpenUsesRouteAndStillDeletes() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(), runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
      copyToPasteboard: { _ in })
    _ = runtime.paneCreateServer
    let store = runtime.selectedWorkspaceTabStore
    let tabID = store.selectedTabID
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("missing-source"),
      location: LocalFileLocation(path: "/not-present/private.swift", rootPath: "/not-present"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 1), selectedText: "secret", commentText: "review")
    _ = store.addComposerSourceComment(comment, for: tabID)
    let payload: [String: ActionPayload] = [
      "workspace_tab_id": .string(tabID.rawValue), "comment_id": .string(comment.id.rawValue),
    ]
    let context = runtime.currentActionContext(focusedWindowID: nil)
    let open = ActionRequest(id: "composer.comment.open", payload: payload)
    XCTAssertEqual(runtime.actionDispatcher.dispatch(open, context: context),
      .succeeded(ActionDispatchReceipt(actionID: open.id)))
    let delete = ActionRequest(id: "composer.comment.delete", payload: payload)
    XCTAssertEqual(runtime.actionDispatcher.dispatch(delete, context: context),
      .succeeded(ActionDispatchReceipt(actionID: delete.id)))
    XCTAssertTrue(try XCTUnwrap(store.selectedTab).composerState.composerDraft.sourceComments.isEmpty)
    XCTAssertEqual(runtime.actionDispatcher.dispatch(open, context: context),
      .unavailable(ComposerCommentActionHandlers.missingComment))
  }

  func testComposerClearAndDeleteRemainBoundToCapturedTab() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(), copyToPasteboard: { _ in })
    let store = runtime.selectedWorkspaceTabStore
    let ownerID = store.selectedTabID
    let context = runtime.currentActionContext(focusedWindowID: nil)
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("shared-id"), location: LocalFileLocation(path: "/repo/file.swift"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 1), selectedText: "source", commentText: "comment")
    _ = store.updateComposerDraftBody("owner", for: ownerID)
    _ = store.addComposerSourceComment(comment, for: ownerID)
    _ = store.createTab()
    let otherID = store.selectedTabID
    XCTAssertNotEqual(ownerID, otherID)
    _ = store.updateComposerDraftBody("other", for: otherID)
    _ = store.addComposerSourceComment(comment, for: otherID)
    let otherDraft = try XCTUnwrap(store.selectedTab).composerState.composerDraft
    let delete = ActionRequest(id: "composer.comment.delete", payload: [
      "workspace_tab_id": .string(ownerID.rawValue), "comment_id": .string(comment.id.rawValue)])
    XCTAssertEqual(runtime.actionDispatcher.dispatch(delete, context: context),
      .succeeded(ActionDispatchReceipt(actionID: delete.id)))
    XCTAssertEqual(store.tabs.first { $0.id == ownerID }?.composerState.composerDraft.bodyText, "owner")
    XCTAssertEqual(store.tabs.first { $0.id == otherID }?.composerState.composerDraft, otherDraft)
    _ = store.addComposerSourceComment(comment, for: ownerID)
    let clear = ActionRequest(id: "composer.clear")
    XCTAssertEqual(runtime.actionDispatcher.dispatch(clear, context: context),
      .succeeded(ActionDispatchReceipt(actionID: clear.id)))
    XCTAssertEqual(store.tabs.first { $0.id == ownerID }?.composerState.composerDraft, ComposerDraft())
    XCTAssertEqual(store.tabs.first { $0.id == otherID }?.composerState.composerDraft, otherDraft)
    XCTAssertTrue(store.tabs.allSatisfy { !$0.composerState.presentation.isVisible })
  }

  func testComposerActivityAndTraceRedactTextAndPathsForEveryOutcome() throws {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "secret tab"),
      repo: RepoActionContext(root: "/secret/repo"))
    let trace = RuntimeTraceContext(traceID: "trace", spanID: "span")
    for id: ActionID in ["composer.copy", "composer.clear", "composer.comment.open", "composer.comment.delete"] {
      let request = ActionRequest(id: id, payload: ["path": .string("/secret/source"), "comment_id": .string("comment")])
      for result: ActionDispatchResult in [
        .succeeded(ActionDispatchReceipt(actionID: id)),
        .unavailable(ActionUnavailable(reason: "secret body", diagnosticCode: "missing")),
        .failed(ActionDispatchFailure(message: "secret clipboard", diagnostic: ActionDispatchDiagnostic(
          actionID: id, domain: .system, severity: .error, recovery: .retryable,
          message: "/secret/source", diagnosticCode: "failed"))),
      ] {
        let draft = try XCTUnwrap(ComposerActionReporting.activity(result, request: request, context: context, trace: trace))
        XCTAssertEqual(draft.actionID, id)
        XCTAssertEqual(draft.traceID, "trace")
        XCTAssertEqual(draft.spanID, "span")
        XCTAssertFalse(String(describing: draft).contains("secret"))
        XCTAssertFalse(String(describing: RuntimeLaunchBootstrap.dispatchSpanAttributes(
          request: request, source: "command_palette", context: context)).contains("secret"))
        XCTAssertFalse(String(describing: ComposerActionReporting.resultAttributes(result)).contains("secret"))
      }
    }
  }
}
