import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct ComposerCommentPaletteSwiftPMTests {
  @Test
  func rowsCarryTabAndCommentIdentityAndSearchTextAndLocation() throws {
    let comment = try Self.comment()
    let context = Self.context("tab-a")
    let rows = ComposerRootSearchSource().rows(
      tabID: "tab-a", comments: [comment], context: context, sourceAvailable: { _ in false })
    let row = try #require(rows.first)
    #expect(row.title == comment.commentText)
    #expect(row.subtitle == "Sources/Secret.swift, L7-L9")
    #expect(row.category == "Composer")
    #expect(row.kind == .comment)
    #expect(row.primaryAction.actionID == "composer.comment.open")
    #expect(!row.primaryAction.enabled)
    #expect(row.primaryAction.unavailableReason == "Comment source is no longer available.")
    #expect(row.secondaryActions.map(\.actionID) == ["composer.comment.delete"])
    #expect(row.secondaryActions[0].enabled)
    #expect(row.primaryAction.payload == ["workspace_tab_id": .string("tab-a"), "comment_id": .string("comment")])
    #expect(row.secondaryActions[0].payload == row.primaryAction.payload)
    for query in ["investigate", "Secret.swift", "L7-L9"] {
      #expect(RootSearchEngine().search(RootSearchQuery(query), rows: rows, usage: [:], context: context, limit: 20)
        .sections.flatMap(\.rows).count == 1)
    }
    #expect(ComposerRootSearchSource().rows(
      tabID: "tab-b", comments: [comment], context: context, sourceAvailable: { _ in true }).isEmpty)
  }

  @Test
  func staleIdentityAndUnavailableSourceNeverOpenOrDeleteAnotherTab() throws {
    let state = State(comment: try Self.comment())
    var composer = Self.composer()
    composer.comments = Self.handlers(state)
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(composerActions: composer))
    let open = Self.request("composer.comment.open")
    let delete = Self.request("composer.comment.delete")
    let context = Self.context("tab-a").capturedActionContext
    state.sourceAvailable = false
    #expect(dispatcher.availability(open, context: context) == .unavailable(ComposerCommentActionHandlers.missingSource))
    #expect(dispatcher.availability(delete, context: context) == .available)
    #expect(dispatcher.dispatch(open, context: context) == .unavailable(ComposerCommentActionHandlers.missingSource))
    #expect(state.opened.isEmpty)
    #expect(dispatcher.dispatch(delete, context: Self.context("tab-b").capturedActionContext)
      == .unavailable(ComposerCommentActionHandlers.missingComment))
    #expect(state.deleted.isEmpty)
    #expect(dispatcher.dispatch(delete, context: context) == .succeeded(ActionDispatchReceipt(actionID: delete.id)))
    #expect(state.deleted == ["tab-a"])
    #expect(dispatcher.dispatch(delete, context: context) == .unavailable(ComposerCommentActionHandlers.missingComment))
    #expect(state.deleted == ["tab-a"])
    #expect(dispatcher.dispatch(open, context: context) == .unavailable(ComposerCommentActionHandlers.missingComment))
  }

  @Test
  func openPropagatesRoutingOutcomeAndClosedTabRejectsOldRequest() throws {
    let state = State(comment: try Self.comment())
    let handlers = Self.handlers(state)
    let request = Self.request("composer.comment.open")
    let context = Self.context("tab-a").capturedActionContext
    #expect(handlers.open(request, context, .none) == .succeeded(ActionDispatchReceipt(actionID: request.id)))
    state.openResult = .unavailable(ComposerCommentActionHandlers.missingSource)
    #expect(handlers.open(request, context, .none) == .unavailable(ComposerCommentActionHandlers.missingSource))
    state.tabExists = false
    #expect(handlers.open(request, context, .none) == .unavailable(ComposerCommentActionHandlers.missingComment))
    #expect(state.opened == ["tab-a", "tab-a"])
  }

  private static func handlers(_ state: State) -> ComposerCommentActionHandlers {
    ComposerCommentActionHandlers(
      comment: { tab, id in
        state.tabExists && tab == "tab-a" && state.comment?.id == id ? state.comment : nil
      }, sourceAvailable: { _, _ in state.sourceAvailable },
      openSource: { tab, _ in state.opened.append(tab); return state.openResult },
      deleteComment: { tab, _ in state.deleted.append(tab); state.comment = nil; return .updated })
  }

  private static func composer() -> ComposerActionHandlers {
    ComposerActionHandlers(
      selectedState: { nil }, updatePresentation: { _, _ in .updated }, clearDraft: { _ in .updated },
      clearSubmittedDraft: { _, _ in .updated }, deliver: { _ in .delivered })
  }

  private static func context(_ tab: WorkspaceTabID) -> RootSearchContext {
    RootSearchContext(
      capturedActionContext: ActionContextSnapshot(workspaceTab: WorkspaceTabContext(id: tab, index: 0, title: "Tab")),
      activeContexts: [.workspaceTab], paletteOpen: true)
  }

  private static func request(_ id: ActionID) -> ActionRequest {
    ActionRequest(id: id, payload: ["workspace_tab_id": .string("tab-a"), "comment_id": .string("comment")])
  }

  private static func comment() throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID("comment"),
      location: LocalFileLocation(path: "/private/repo/Sources/Secret.swift", rootPath: "/private/repo"),
      lineRange: ComposerSourceLineRange(startLine: 7, endLine: 9), selectedText: "sensitive capture",
      commentText: "investigate this")
  }

  private final class State: @unchecked Sendable {
    var comment: ComposerSourceComment?
    var sourceAvailable = true
    var tabExists = true
    var openResult: ComposerActionUpdateResult = .updated
    var opened: [WorkspaceTabID] = []
    var deleted: [WorkspaceTabID] = []
    init(comment: ComposerSourceComment) { self.comment = comment }
  }
}
