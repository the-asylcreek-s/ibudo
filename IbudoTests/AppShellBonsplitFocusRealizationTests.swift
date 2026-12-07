import AppKit
import Bonsplit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitFocusRealizationTests: XCTestCase {
  func testDiffRendererHostReverifiesOnlyForANewerFocusRevision() {
    let container = DiffRendererHostContainerView()
    var focusCount = 0

    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 1,
      focusRuntime: { focusCount += 1 })
    container.layout()
    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 1,
      focusRuntime: { focusCount += 1 })
    container.layout()
    XCTAssertEqual(focusCount, 1)

    container.updateFocus(
      isVisible: true,
      isKeyboardFocused: true,
      keyboardFocusRevision: 2,
      focusRuntime: { focusCount += 1 })
    XCTAssertEqual(focusCount, 1)
    container.layout()
    XCTAssertEqual(focusCount, 2)
  }

  private func makeSurface() -> BonsplitWorkspaceTabSurface {
    let initialLayoutState = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )
    return BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: initialLayoutState,
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          fallbackTitle: "Terminal 1"
        )
      ],
      applySnapshot: { _ in .applied("tab-1") },
      focusPaneContent: { .focused($0) },
      recordIgnoredFocusCallback: { _, _ in },
      dispatchAction: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "dispatch_unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      }
    )
  }
}
