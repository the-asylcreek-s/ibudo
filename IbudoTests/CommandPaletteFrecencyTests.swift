@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class CommandPaletteFrecencyTests: XCTestCase {
  func testSuccessfulPrimaryAndSecondaryActionsRecordSelectedItemForEveryDynamicKind() {
    for kind in [
      RootSearchResultKind.action, .snippet, .file, .ssh, .gitBranch, .recentLocation, .diagnostic,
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

  /// The action can take the palette's workspace away: a switch to another one, or a new tab.
  func testAnActionThatLeavesThePalettesWorkspaceStillRecordsUsage() async {
    for isAsync in [false, true] {
      let row = item(.action)
      var workspace = "first"
      var recorded: [ActionID] = []
      let leave: @MainActor (ActionRequest) -> ActionDispatchResult = { request in
        workspace = "second"
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
      let controller = CommandPaletteController(
        searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
        dispatchWithConfirmation: { request, _, _ in leave(request) },
        needsDispatchContextPreflight: { _, _ in isAsync },
        dispatchAfterPreflight: { request, _ in leave(request) },
        recordUsage: { recorded.append($0) })
      controller.trackWorkspaceIdentity { workspace }
      controller.open(context: ActionContextSnapshot())

      controller.runSelected()
      await controller.waitForPendingDispatchForTesting()

      XCTAssertEqual(workspace, "second")
      XCTAssertEqual(recorded, [row.usageID], "async: \(isAsync)")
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
      category: "Test", typeLabel: "Test", actionID: nil,
      primaryAction: RootSearchAction(title: "Open", actionID: "test.open", enabled: true),
      secondaryActions: [RootSearchAction(title: "Copy", actionID: "test.copy", enabled: true)])
  }
}
