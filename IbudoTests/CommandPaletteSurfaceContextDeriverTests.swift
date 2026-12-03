import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

final class CommandPaletteSurfaceContextDeriverTests: XCTestCase {
  func testPaletteSurfaceContextsAreSharedAcrossFocusOwners() {
    let pane = PaneActionContext(id: "pane-1", index: 0, kind: .diff, title: "Diff")
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab 1"),
      selectedPane: pane,
      activePanelMode: .git
    )
    let full: [ActionContext] = [.diffPane, .pane, .gitPanel, .workspaceTab, .workspace]
    let owners: [FocusTransitionOwner?] = [
      nil, .terminal, .pane, .commandPalette, .nativeTextInput, FocusTransitionOwner.none,
    ]

    for owner in owners {
      XCTAssertEqual(
        CommandPaletteSurfaceContextDeriver.activeContexts(capturedOwner: owner, context: context),
        full, String(describing: owner))
    }
    XCTAssertEqual(
      CommandPaletteSurfaceContextDeriver.activeContexts(
        capturedOwner: .composer, context: context),
      [.composer] + full)
    XCTAssertEqual(
      CommandPaletteSurfaceContextDeriver.activeContexts(capturedOwner: .modal, context: context),
      [.workspaceTab, .workspace])
  }
}
