import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

extension CommandPaletteControllerTests {
  func testRunRowAtIndexRunsThatRowInDisplayOrderAcrossSections() {
    var dispatchedActionIDs: [ActionID] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [
          RootSearchSection(
            title: "Recent",
            rows: [Self.row(actionID: "test.one"), Self.row(actionID: "test.two")]),
          RootSearchSection(
            title: "Commands",
            rows: [Self.row(actionID: "test.three"), Self.row(actionID: "test.four")]),
        ]
      },
      dispatch: { request, _ in
        dispatchedActionIDs.append(request.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runRow(at: 2)

    XCTAssertEqual(dispatchedActionIDs, ["test.three"])
  }

  func testRunRowAtIndexBeyondShownRowsDoesNothing() {
    var rows = [Self.row(actionID: "test.one"), Self.row(actionID: "test.two")]
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: rows)] },
      dispatch: { request, _ in
        XCTFail("No row should run.")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in XCTFail("No row should record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runRow(at: 2)
    rows = []
    controller.updateQuery("none")
    controller.runRow(at: 0)

    XCTAssertTrue(controller.isOpen)
  }
}
