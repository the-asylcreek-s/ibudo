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
    var recorded: [ActionID] = []
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, context in
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(recorded, ["diagnostics.copy_action_context"])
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

  func testConfirmationRequiredRestoresPaletteAndShowsFeedback() {
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        .requiresConfirmation(
          ActionConfirmationPrompt(
            title: "Discard Changes",
            message: "Discard selected changes?",
            destructive: true
          ))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("discard")
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "discard")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(controller.feedback, "Confirmation is not available yet.")
  }

  private static func row() -> RootSearchRow {
    RootSearchRowFixture.action()
  }
}
