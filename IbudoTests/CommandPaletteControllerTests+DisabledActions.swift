import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

extension CommandPaletteControllerTests {
  private static let refused = "Nothing to fetch."

  private static func disabledRow(
    primary: RootSearchAction? = nil, secondary: [RootSearchAction]
  ) -> RootSearchRow {
    RootSearchRow(
      id: "git-remote:origin", kind: .gitRemote, title: "origin", subtitle: "Remote",
      category: "Git", typeLabel: RootSearchResultKind.gitRemote.typeLabel, actionID: nil,
      context: .gitPanel,
      primaryAction: primary
        ?? RootSearchAction(
          title: "Fetch", actionID: "git.fetch", enabled: false, unavailableReason: refused),
      secondaryActions: secondary)
  }

  private static let publish = RootSearchAction(
    title: "Publish Current Branch", actionID: "git.publish", enabled: true)
  private static let refusedDrop = RootSearchAction(
    title: "Drop", actionID: "git.drop_stash", enabled: false, unavailableReason: "Pending.")

  private func controller(_ row: RootSearchRow) -> CommandPaletteController {
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Git", rows: [row])] },
      dispatch: { request, _ in
        XCTFail("A disabled action must not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in XCTFail("A disabled action must not record usage.") }
    )
    controller.open(context: ActionContextSnapshot())
    return controller
  }

  func testEnterOnDisabledPrimaryShowsItsReasonWithoutDispatching() {
    let controller = controller(Self.disabledRow(secondary: []))

    controller.runSelected()

    XCTAssertEqual(controller.feedback, Self.refused)
    XCTAssertTrue(controller.isOpen)
  }

  func testNumberShortcutAndClickOnDisabledRowShowTheReasonWithoutDispatching() {
    let row = Self.disabledRow(secondary: [])
    let controller = controller(row)

    // ⌘1 reaches the controller as runRow(at:); a click as runRow(at:renderedRowID:).
    controller.runRow(at: 0)
    XCTAssertEqual(controller.feedback, Self.refused)
    controller.feedback = nil
    controller.runRow(at: 0, renderedRowID: row.id)
    XCTAssertEqual(controller.feedback, Self.refused)
    XCTAssertTrue(controller.isOpen)
  }

  func testDisabledPrimaryWithoutReasonFallsBackToItsTitle() {
    let primary = RootSearchAction(title: "Current Branch", actionID: nil, enabled: false)
    let controller = controller(Self.disabledRow(primary: primary, secondary: []))

    controller.runSelected()

    XCTAssertEqual(controller.feedback, "Current Branch")
  }

  func testActionListShowsDisabledActionsWithReasonsAndHidesThoseWithout() {
    let hidden = RootSearchAction(title: "Hidden", actionID: "git.hidden", enabled: false)
    let controller = controller(
      Self.disabledRow(secondary: [Self.publish, Self.refusedDrop, hidden]))

    controller.openActionList()

    XCTAssertEqual(
      controller.actionListRenderModel?.rows.map(\.title), ["Fetch", "Publish Current Branch", "Drop"])
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.isEnabled), [false, true, false])
  }

  func testActionListFeedbackFollowsTheHighlightedDisabledAction() {
    let controller = controller(Self.disabledRow(secondary: [Self.publish, Self.refusedDrop]))

    controller.openActionList()
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.isSelected), [false, true, false])
    XCTAssertNil(controller.feedback)  // Opens on the first runnable action.

    controller.moveActionListSelection(-1)
    XCTAssertEqual(controller.feedback, Self.refused)

    controller.moveActionListSelection(2)
    XCTAssertEqual(controller.feedback, "Pending.")

    controller.updateActionListQuery("publish")
    XCTAssertNil(controller.feedback)

    controller.updateActionListQuery("drop")
    XCTAssertEqual(controller.feedback, "Pending.")
    controller.closeActionListRequestingParentSearchFocus()
    XCTAssertNil(controller.feedback)
  }

  func testEnterOnDisabledActionListEntryShowsItsReasonAndKeepsTheListOpen() {
    let controller = controller(Self.disabledRow(secondary: [Self.publish, Self.refusedDrop]))
    controller.openActionList()
    controller.moveActionListSelection(1)
    controller.feedback = nil

    controller.runActionListSelected()

    XCTAssertEqual(controller.feedback, "Pending.")
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertTrue(controller.isOpen)
  }

  func testRowWithoutListedSecondaryActionsSaysThereAreNoActions() {
    let controller = controller(Self.disabledRow(secondary: []))

    controller.openActionList()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.feedback, "No actions for this item.")
  }
}
