@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class CommandPaletteFrecencyTests: XCTestCase {
  func testSuccessfulPrimaryAndSecondaryActionsRecordSelectedItemForEveryDynamicKind() {
    for kind in [
      RootSearchResultKind.action, .snippet, .file, .ssh, .pane, .gitBranch, .recentLocation,
      .diagnostic,
    ] {
      for secondary in [false, true] {
        let row = item(kind)
        var recorded: [ActionID] = []
        let controller = CommandPaletteController(
          searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
          dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
          recordUsage: { recorded.append($0) })
        controller.open(context: ActionContextSnapshot())
        if secondary {
          controller.openActionList()
          controller.selectActionListRow(1)
          controller.runActionListSelected()
        } else {
          controller.runSelected()
        }
        XCTAssertEqual(recorded, [row.usageID], "\(kind), secondary: \(secondary)")
      }
    }
  }

  func testFailedDynamicDispatchDoesNotRecordUsage() {
    let row = item(.file)
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .unavailable(ActionUnavailable(reason: "Gone", diagnosticCode: "gone")) },
      recordUsage: { _ in XCTFail("Unsuccessful selections must not affect ranking") })
    controller.open(context: ActionContextSnapshot())
    controller.runSelected()
    XCTAssertTrue(controller.isOpen)
  }

  private func item(_ kind: RootSearchResultKind) -> RootSearchRow {
    RootSearchRow(
      id: "item:zulu", kind: kind, title: "Zulu", subtitle: nil,
      category: "Test", typeLabel: "Test", actionID: nil, shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open", actionID: "test.open", enabled: true),
      secondaryActions: [RootSearchAction(title: "Copy", actionID: "test.copy", enabled: true)])
  }
}
