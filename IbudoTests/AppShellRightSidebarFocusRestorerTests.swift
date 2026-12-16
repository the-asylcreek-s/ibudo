import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellRightSidebarFocusRestorerTests: XCTestCase {
  func testClosePreservesComposerPaletteAndModalOwners() {
    var dispatches = 0
    let coordinator = FocusTransitionCoordinator(dispatchPaneFocus: { _, _ in
      dispatches += 1
      return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    })
    for usesCoordinator in [false, true] {
      let restorer = AppShellRightSidebarFocusRestorer(
        focusTransitionCoordinator: usesCoordinator ? coordinator : nil,
        dispatchWorkspaceTabAction: { request in
          dispatches += 1
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        })
      let opened = Self.context(tabID: "tab-1", paneID: "pane-1")
      var composer = opened
      composer.composerFocused = true
      restorer.restorePaneFocusAfterSidebarClose(openedContext: opened, currentContext: composer)
      restorer.restorePaneFocusAfterSidebarClose(
        openedContext: opened, currentContext: opened, commandPaletteIsOpen: true)
      restorer.restorePaneFocusAfterSidebarClose(
        openedContext: opened, currentContext: opened, preserveCurrentResponder: true)
      var modal = opened
      modal.modalState = "test-modal"
      restorer.restorePaneFocusAfterSidebarClose(openedContext: opened, currentContext: modal)
    }
    XCTAssertEqual(dispatches, 0)
  }

  func testCloseRestoresCurrentPaneThroughCoordinator() {
    var coordinatorRequests: [(PaneContentID, ActionContextSnapshot)] = []
    var fallbackRequests: [ActionRequest] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, context in
        coordinatorRequests.append((paneID, context))
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { request in
        fallbackRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-6"),
      currentContext: Self.context(
        tabID: "tab-1",
        keyboardOwnerPane: PaneActionContext(
          id: "pane-current",
          index: 1,
          kind: .browser,
          title: "Browser"
        )
      )
    )

    XCTAssertEqual(coordinatorRequests.map(\.0.rawValue), ["pane-current"])
    XCTAssertEqual(coordinatorRequests.first?.1.workspaceTab?.id.rawValue, "tab-1")
    XCTAssertEqual(coordinatorRequests.first?.1.keyboardOwnerPane?.id.rawValue, "pane-current")
    XCTAssertEqual(coordinatorRequests.first?.1.keyboardOwnerPane?.kind, .browser)
    XCTAssertTrue(fallbackRequests.isEmpty)
  }

  func testCloseFallsBackToPaneFocusDispatchWithoutCoordinator() {
    var fallbackRequests: [ActionRequest] = []
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: nil,
      dispatchWorkspaceTabAction: { request in
        fallbackRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-1"),
      currentContext: Self.context(tabID: "tab-1", paneID: "pane-2")
    )

    XCTAssertEqual(fallbackRequests.map(\.id), ["pane.focus"])
    XCTAssertEqual(fallbackRequests.first?.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(fallbackRequests.first?.payload["pane_id"], .string("pane-2"))
  }

  func testCloseSkipsRestoreWhenTabChanged() {
    var coordinatorRequests: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        coordinatorRequests.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { _ in
        XCTFail("Unexpected fallback dispatch")
        return .unavailable(
          ActionUnavailable(reason: "unexpected", diagnosticCode: "unexpected_dispatch")
        )
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-1"),
      currentContext: Self.context(tabID: "tab-2", paneID: "pane-2")
    )

    XCTAssertTrue(coordinatorRequests.isEmpty)
  }

  func testCloseFallsBackToOpenedPaneWhenCurrentContextHasNoPaneTarget() {
    var coordinatorRequests: [(PaneContentID, ActionContextSnapshot)] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, context in
        coordinatorRequests.append((paneID, context))
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { _ in
        XCTFail("Unexpected fallback dispatch")
        return .unavailable(
          ActionUnavailable(reason: "unexpected", diagnosticCode: "unexpected_dispatch")
        )
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(
        tabID: "tab-1",
        keyboardOwnerPane: nil,
        selectedPaneID: "selected-pane",
        deliveryTargetPaneID: "delivery-pane",
        lastTerminalLikePaneID: "terminal-pane"
      ),
      currentContext: Self.context(tabID: "tab-1", keyboardOwnerPane: nil)
    )

    XCTAssertEqual(coordinatorRequests.map(\.0.rawValue), ["delivery-pane"])
    XCTAssertEqual(coordinatorRequests.first?.1.workspaceTab?.id.rawValue, "tab-1")
    XCTAssertNil(coordinatorRequests.first?.1.keyboardOwnerPane)
  }

  func testCloseRestoresCurrentSelectedPaneWhenKeyboardOwnerAndDeliveryTargetAreNil() {
    var coordinatorRequests: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        coordinatorRequests.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { _ in
        XCTFail("Unexpected fallback dispatch")
        return .unavailable(
          ActionUnavailable(reason: "unexpected", diagnosticCode: "unexpected_dispatch")
        )
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(
        tabID: "tab-1",
        keyboardOwnerPane: nil,
        selectedPaneID: "selected-pane",
        deliveryTargetPaneID: nil,
        lastTerminalLikePaneID: "terminal-pane"
      ),
      currentContext: Self.context(
        tabID: "tab-1",
        keyboardOwnerPane: nil,
        selectedPaneID: "current-selected-pane"
      )
    )

    XCTAssertEqual(coordinatorRequests.map(\.rawValue), ["current-selected-pane"])
  }

  func testCloseFallbackDispatchUsesCurrentPaneTargetWithoutCoordinator() {
    var fallbackRequests: [ActionRequest] = []
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: nil,
      dispatchWorkspaceTabAction: { request in
        fallbackRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(
        tabID: "tab-1",
        keyboardOwnerPane: nil,
        selectedPaneID: "selected-pane",
        deliveryTargetPaneID: "delivery-pane",
        lastTerminalLikePaneID: "terminal-pane"
      ),
      currentContext: Self.context(tabID: "tab-1", paneID: "current-pane")
    )

    XCTAssertEqual(fallbackRequests.map(\.id), ["pane.focus"])
    XCTAssertEqual(fallbackRequests.first?.payload["pane_id"], .string("current-pane"))
  }

  func testModeSwapRestoresPaneOnlyWhenTheRemovedPanelHeldTheKeyboard() {
    var focused: [PaneContentID] = []
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: FocusTransitionCoordinator(dispatchPaneFocus: { paneID, _ in
        focused.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }),
      dispatchWorkspaceTabAction: { _ in
        XCTFail("Unexpected fallback dispatch")
        return .unavailable(ActionUnavailable(reason: "unexpected", diagnosticCode: "unexpected"))
      })
    let files = RightSidebarPresentationState(activeMode: .files, isVisible: true)
    let git = RightSidebarPresentationState(activeMode: .git, isVisible: true)
    let hidden = RightSidebarPresentationState(activeMode: .files, isVisible: false)
    let context = Self.context(tabID: "tab-1", paneID: "pane-1")
    func swap(
      _ old: RightSidebarPresentationState, _ new: RightSidebarPresentationState,
      ownsKeyboard: Bool = true, paletteOpen: Bool = false
    ) {
      restorer.restorePaneFocusAfterModeSwap(
        from: old, to: new, sidebarOwnsKeyboard: ownsKeyboard, context: context,
        commandPaletteIsOpen: paletteOpen)
    }

    swap(files, git, ownsKeyboard: false)
    swap(files, git, paletteOpen: true)
    swap(hidden, git)
    swap(files, hidden)
    XCTAssertEqual(focused, [])

    swap(files, git)
    XCTAssertEqual(focused, ["pane-1"])
  }

  private static func context(tabID: WorkspaceTabID, paneID: PaneContentID)
    -> ActionContextSnapshot
  {
    context(
      tabID: tabID,
      keyboardOwnerPane: PaneActionContext(
        id: paneID,
        index: 0,
        kind: .terminal,
        title: "Pane"
      )
    )
  }

  private static func context(
    tabID: WorkspaceTabID,
    keyboardOwnerPane: PaneActionContext?,
    selectedPaneID: PaneContentID? = nil,
    deliveryTargetPaneID: PaneContentID? = nil,
    lastTerminalLikePaneID: PaneContentID? = nil
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Tab"),
      keyboardOwnerPane: keyboardOwnerPane,
      selectedPane: selectedPaneID.map {
        PaneActionContext(id: $0, index: 1, kind: .filePreview, title: "Selected")
      },
      deliveryTargetPane: deliveryTargetPaneID.map {
        PaneActionContext(id: $0, index: 2, kind: .filePreview, title: "Delivery")
      },
      lastTerminalLikePane: lastTerminalLikePaneID.map { TerminalLikeActionContext(id: $0) }
    )
  }
}
