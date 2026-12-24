import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension CommandPaletteControllerTests {
  func testActionListInvalidatedByNewResultsHandsFocusBackToTheSearchField() {
    var replaced = false
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Results", rows: [replaced ? Self.row() : Self.snippetLikeRow()])]
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.paste")) },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    let token = controller.parentSearchFocusRequestToken

    replaced = true
    controller.refreshResultsIfOpen()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.parentSearchFocusRequestToken, token + 1)
  }

  func testBranchModalFocusTransfersUntilClaimedAndFinishesExactlyOnce() throws {
    var restoreReasons: [FocusTransitionReason] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = branchModalController(
      coordinator: coordinator,
      dispatch: {
        .succeeded(ActionDispatchReceipt(actionID: $0.id))
      }
    )
    let context = branchModalContext()

    controller.open(context: context)
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertTrue(restoreReasons.isEmpty)
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)

    let claim = try XCTUnwrap(controller.claimTransferredFocus())
    XCTAssertEqual(claim.context, context)
    XCTAssertTrue(controller.finishTransferredFocus(claim))
    XCTAssertEqual(restoreReasons, [.commandPaletteActionCompleted])
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
    XCTAssertFalse(controller.finishTransferredFocus(claim))
    XCTAssertEqual(restoreReasons, [.commandPaletteActionCompleted])
  }

  func testBranchModalRefusalFromActionListReopensPaletteWithReason() {
    var restoreReasons: [FocusTransitionReason] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = branchModalController(
      coordinator: coordinator,
      dispatch: { _ in
        .unavailable(ActionUnavailable(
          reason: "A branch operation is already in progress.",
          diagnosticCode: "git_branch_mutation_pending"))
      }
    )

    let refusals = PaletteRefusals(controller)
    controller.open(context: branchModalContext())
    let results = controller.results
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.results, results)
    XCTAssertEqual(refusals.last, "A branch operation is already in progress.")
    XCTAssertNil(controller.claimTransferredFocus())
    XCTAssertTrue(restoreReasons.isEmpty)
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)

    controller.close()
    XCTAssertEqual(restoreReasons, [.commandPaletteClosed])
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
  }

  func testBranchModalPresentationFailureReopensPaletteWithMessage() {
    var restoreReasons: [FocusTransitionReason] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = branchModalController(
      coordinator: coordinator,
      dispatch: { request in
        .failed(
          ActionDispatchFailure(
            message: "Could not present branch modal.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: request.id,
              domain: .git,
              severity: .error,
              recovery: .retryable,
              message: "Could not present branch modal.",
              diagnosticCode: "branch_modal_presentation_failed"
            )
          ))
      }
    )

    let refusals = PaletteRefusals(controller)
    controller.open(context: branchModalContext())
    let results = controller.results
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.results, results)
    XCTAssertEqual(refusals.last, "Could not present branch modal.")
    XCTAssertNil(controller.claimTransferredFocus())
    XCTAssertTrue(restoreReasons.isEmpty)
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)
  }

  func testRemoteRefusalShowsFeedbackForActionThatWouldTransferFocus() {
    let controller = branchModalController(
      coordinator: FocusTransitionCoordinator(),
      dispatch: { _ in
        .unavailable(ActionUnavailable(
          reason: "Remote server offline.",
          diagnosticCode: "remote_workspace_offline"))
      }
    )

    let refusals = PaletteRefusals(controller)
    controller.open(context: branchModalContext())
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(refusals.last, "Remote server offline.")
    XCTAssertNil(controller.claimTransferredFocus())
  }

  func testNewPaletteSessionCancelsClaimedBranchModalFocusTransfer() {
    var restoreReasons: [FocusTransitionReason] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = branchModalController(
      coordinator: coordinator,
      dispatch: {
        .succeeded(ActionDispatchReceipt(actionID: $0.id))
      }
    )

    controller.open(context: branchModalContext())
    controller.openActionList()
    controller.runActionListSelected()
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)
    let staleClaim = controller.claimTransferredFocus()
    XCTAssertNotNil(staleClaim)

    controller.open(context: branchModalContext(generation: 8))

    XCTAssertNil(controller.claimTransferredFocus())
    if let staleClaim {
      XCTAssertFalse(controller.finishTransferredFocus(staleClaim))
    }
    XCTAssertTrue(restoreReasons.isEmpty)
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)

    controller.close()
    XCTAssertEqual(restoreReasons, [.commandPaletteClosed])
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
  }

  func testClaimedBranchModalFocusTransferCanBeCancelledWithoutRestore() throws {
    var restoreReasons: [FocusTransitionReason] = []
    let coordinator = FocusTransitionCoordinator(
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = branchModalController(
      coordinator: coordinator,
      dispatch: {
        .succeeded(ActionDispatchReceipt(actionID: $0.id))
      }
    )

    controller.open(context: branchModalContext())
    controller.openActionList()
    controller.runActionListSelected()
    let claim = try XCTUnwrap(controller.claimTransferredFocus())

    XCTAssertTrue(controller.cancelTransferredFocus(claim))
    XCTAssertFalse(controller.finishTransferredFocus(claim))
    XCTAssertTrue(restoreReasons.isEmpty)
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
  }

  private func branchModalController(
    coordinator: FocusTransitionCoordinator,
    dispatch: @escaping @MainActor (ActionRequest) -> ActionDispatchResult
  ) -> CommandPaletteController {
    let row = RootSearchRow(
      id: "git-branch:refs/heads/main",
      kind: .gitBranch,
      title: "main",
      subtitle: "Local branch",
      category: "Git",
      typeLabel: "Branch",
      actionID: nil,
      context: .gitPanel,
      primaryAction: RootSearchAction(
        title: "Unavailable",
        actionID: nil,
        enabled: false
      ),
      secondaryActions: [
        RootSearchAction(
          title: "Open Rename Current Branch Modal",
          actionID: "git.open_rename_current_branch_modal",
          enabled: true
        )
      ]
    )
    return CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Git", rows: [row])] },
      dispatch: { request, _ in dispatch(request) },
      transfersFocusAfterSuccessfulDispatch: {
        $0.id == "git.open_rename_current_branch_modal"
      },
      focusCoordinator: coordinator,
      recordUsage: { _ in }
    )
  }

  private func branchModalContext(generation: Int = 7) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: "window-branch",
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .filePreview,
        title: "Preview"
      ),
      repo: RepoActionContext(
        root: "/repo",
        branch: "main",
        contextGeneration: generation
      )
    )
  }

  func testDispatchReleasesPaletteKeyboardBeforeTheActionFocusesItsTarget() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let field = CommandPaletteNSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    var responderDuringDispatch: NSResponder?
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "SSH", rows: [Self.row()])] },
      dispatch: { request, _ in
        responderDuringDispatch = window.firstResponder
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      currentFocusWindow: { window },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runSelected()

    XCTAssertTrue(responderDuringDispatch === window)
  }

  func testRefusedDispatchReopensPaletteAskingForTheKeyboardBack() {
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "SSH", rows: [Self.row()])] },
      dispatch: { _, _ in
        .unavailable(ActionUnavailable(reason: "Busy", diagnosticCode: "busy"))
      },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot())
    let token = controller.parentSearchFocusRequestToken

    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertGreaterThan(controller.parentSearchFocusRequestToken, token)
  }

  func testCloseLeavesAnotherFieldsKeyboardAlone() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      currentFocusWindow: { window },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.close()

    XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === field)
  }
}
