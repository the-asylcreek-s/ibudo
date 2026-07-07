import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class ComposerActionTests: XCTestCase {
  func testToggleOpenedPassesDispatchContextToFocusCallback() {
    let tabID = WorkspaceTabID("tab-1")
    let focusedPane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Tab"),
      keyboardOwnerPane: focusedPane,
      selectedPane: focusedPane,
      deliveryTargetPane: focusedPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: focusedPane.id)
    )
    let initialState = ComposerActionState(
      workspaceTabID: tabID,
      draft: ComposerDraft(),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    let callbackContext = CallbackContextRecorder()
    let handlers = ComposerActionHandlers(
      selectedStateForContext: { _ in initialState },
      updatePresentation: { _, _ in .updated },
      updateDraftBody: { _, _ in .updated },
      clearSubmittedDraftBody: { _, _ in .updated },
      deliver: { _ in .unavailable(.missingRuntime) },
      onToggleOpened: { _, context in callbackContext.record(context) }
    )

    let result = handlers.toggle(ActionRequest(id: "composer.toggle"), context, .none)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "composer.toggle")))
    XCTAssertEqual(callbackContext.recordedContext?.keyboardOwnerPane?.id, focusedPane.id)
    XCTAssertEqual(callbackContext.recordedContext?.focusedWindowID, "window-1")
  }
}

private final class CallbackContextRecorder: @unchecked Sendable {
  private(set) var recordedContext: ActionContextSnapshot?

  func record(_ context: ActionContextSnapshot) {
    recordedContext = context
  }
}
