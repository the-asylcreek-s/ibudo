import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteControllerTests: XCTestCase {
  func testOpenCapturesContextAndResetsQuery() {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      recordUsage: { _ in }
    )

    controller.query = "old"
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
  }

  func testSearchUpdatesResultsAndSelection() {
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { query in
        query.rawValue == "copy" ? [RootSearchSection(title: "Results", rows: [row])] : []
      },
      dispatch: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("copy")

    XCTAssertEqual(controller.results.sections.first?.rows.first?.id, row.id)
    XCTAssertEqual(controller.selectedIndex, 0)
  }

  func testRunSelectedDispatchesWithCapturedContextAndRecordsSuccess() {
    var dispatchedContext: ActionContextSnapshot?
    var restoredContexts: [ActionContextSnapshot] = []
    var recorded: [ActionID] = []
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, context in
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(recorded, ["diagnostics.copy_action_context"])
    XCTAssertEqual(restoredContexts.map(\.focusedWindowID), ["window-1"])
  }

  func testRunSelectedClosesBeforeDispatchingSuccess() {
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        XCTAssertFalse(controller.isOpen)
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
  }

  func testUnavailableSelectedActionDoesNotRestoreFocusWhilePaletteReopens() {
    var restoredContexts: [ActionContextSnapshot] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { _ in XCTFail("Unavailable action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.feedback, "Action context copying is not available yet.")
    XCTAssertTrue(restoredContexts.isEmpty)
  }

  func testFailedSelectedActionDoesNotRestoreFocusWhilePaletteReopens() {
    var restoredContexts: [ActionContextSnapshot] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        .failed(
          ActionDispatchFailure(
            message: "Copy failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "diagnostics.copy_action_context",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Copy failed.",
              diagnosticCode: "copy_failed"
            )
          ))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { _ in XCTFail("Failed action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.feedback, "Copy failed.")
    XCTAssertTrue(restoredContexts.isEmpty)
  }

  func testCommandKDoesNotDispatchSelectedRow() {
    var dispatchCount = 0
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.showActionPanelUnavailable()

    XCTAssertEqual(dispatchCount, 0)
    XCTAssertEqual(controller.feedback, "Actions are not available yet.")
  }

  func testDismissedClosePaneConfirmationLeavesPaletteClosed() {
    var confirmations: [ActionDispatchConfirmation] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Results", rows: [Self.row(actionID: "pane.close")])]
      },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        return .requiresConfirmation(
          ActionConfirmationPrompt(
            id: "close-pane-1",
            title: "Close Terminal?",
            message: "This terminal is still running.",
            destructive: true
          ))
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return false
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("close")
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertNil(controller.feedback)
    XCTAssertEqual(confirmations, [.none])
  }

  func testConfirmationRequiredCanRetrySelectedAction() {
    var confirmations: [ActionDispatchConfirmation] = []
    var restoredContexts: [ActionContextSnapshot] = []
    var recorded: [ActionID] = []
    let row = Self.row(actionID: "pane.close")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(
            ActionConfirmationPrompt(
              id: "close-pane-1",
              title: "Close Terminal?",
              message: "This terminal is still running.",
              destructive: true
            ))
        case .confirmed("close-pane-1"):
          return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
        case .confirmed:
          return .failed(
            ActionDispatchFailure(
              message: "Wrong confirmation.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "pane.close",
                domain: .system,
                severity: .error,
                recovery: .retryable,
                message: "Wrong confirmation.",
                diagnosticCode: "wrong_confirmation"
              )
            ))
        }
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return true
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(confirmations, [.none, .confirmed("close-pane-1")])
    XCTAssertEqual(recorded, ["pane.close"])
    XCTAssertEqual(restoredContexts.map(\.focusedWindowID), ["window-1"])
  }

  func testAcceptedClosePaneConfirmationLeavesPaletteClosedWhenRetryIsUnavailable() {
    var confirmations: [ActionDispatchConfirmation] = []
    let row = Self.row(actionID: "pane.close")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(
            ActionConfirmationPrompt(
              id: "close-pane-1",
              title: "Close Terminal?",
              message: "This terminal is still running.",
              destructive: true
            ))
        case .confirmed:
          return .unavailable(
            ActionUnavailable(
              reason: "Cannot close the last pane.",
              diagnosticCode: "last_pane_rejected"
            ))
        }
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return true
      },
      recordUsage: { _ in XCTFail("Unavailable retry should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertNil(controller.feedback)
    XCTAssertEqual(confirmations, [.none, .confirmed("close-pane-1")])
  }

  private static func row() -> RootSearchRow {
    RootSearchRowFixture.action()
  }

  private static func row(actionID: ActionID) -> RootSearchRow {
    RootSearchRowFixture.action(actionID: actionID)
  }
}
