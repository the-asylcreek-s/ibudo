import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension CommandPaletteControllerTests {
  func testScopeRowsEnterAndLeaveScopes() {
    let branch = RootSearchRow(
      id: "branch:main", kind: .gitBranch, title: "main", subtitle: nil, category: "Git",
      typeLabel: "Branch", actionID: nil,
      primaryAction: RootSearchAction(title: "Switch", actionID: "git.switch_branch", enabled: true),
      secondaryActions: [])
    var facts = PaletteScopeFacts(hasRepository: true)
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { _ in
        let rows = controller.activeScope == nil ? [Self.row()] : (facts.hasRepository ? [branch] : [])
        return [RootSearchSection(title: "Results", rows: rows)]
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    controller.scopeFacts = { facts }
    let branches = PaletteScopes.scope(id: "branches")

    // Typing a scope's name offers it; Tab enters, Esc returns to the typed query.
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("bra")
    XCTAssertEqual(controller.selectedRow?.title, "Branches")
    controller.tab()
    XCTAssertEqual(controller.activeScope?.id, "branches")
    XCTAssertEqual(controller.query, "")
    XCTAssertEqual(controller.flatRows.map(\.id), ["branch:main"])
    XCTAssertTrue(controller.backspaceOnEmptyQuery())
    XCTAssertNil(controller.activeScope)
    XCTAssertEqual(controller.query, "bra")
    controller.tab()
    controller.escape()
    XCTAssertEqual(controller.query, "bra")
    XCTAssertFalse(controller.backspaceOnEmptyQuery())
    controller.close()

    // A binding opens straight in; Backspace shows the root list, Esc closes.
    controller.open(context: ActionContextSnapshot(), scope: branches)
    XCTAssertEqual(controller.activeScope?.id, "branches")
    XCTAssertTrue(controller.backspaceOnEmptyQuery())
    XCTAssertNil(controller.activeScope)
    XCTAssertEqual(controller.query, "")
    controller.close()
    controller.open(context: ActionContextSnapshot(), scope: branches)
    controller.escape()
    XCTAssertFalse(controller.isOpen)

    // Without data there is no scope row, and the scope explains its empty list.
    facts = PaletteScopeFacts()
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("bra")
    XCTAssertFalse(controller.flatRows.contains { $0.kind == .scope })
    controller.close()
    controller.open(context: ActionContextSnapshot(), scope: branches)
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "Not in a git repository")
    XCTAssertNil(controller.feedback)
  }

  func testFailedDispatchInsideAScopeReturnsToThatScope() {
    var changes: [String?] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in .unavailable(ActionUnavailable(reason: "Busy", diagnosticCode: "busy")) },
      recordUsage: { _ in }
    )
    controller.scopeChanged = { changes.append($0?.id) }

    let refusals = PaletteRefusals(controller)
    controller.open(context: ActionContextSnapshot(), scope: PaletteScopes.scope(id: "branches"))
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(refusals.last, "Busy")
    XCTAssertEqual(controller.activeScope?.id, "branches")
    // Returning loads the scope again, so a refresh that depends on it still runs.
    XCTAssertEqual(changes, ["branches", "branches"])
  }

  func testScopeHookFiresOnEnterAndLeaveAndRowsAppearWhenLoadingFinishesWithoutTyping() {
    var loaded = false
    var facts = PaletteScopeFacts(hasRepository: true, loadingScopeIDs: ["branches"])
    var changes: [String?] = []
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { _ in
        let rows =
          controller.activeScope == nil || loaded
          ? [Self.row()] : []
        return [RootSearchSection(title: "Results", rows: rows)]
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    controller.scopeFacts = { facts }
    controller.scopeChanged = { changes.append($0?.id) }
    let branches = PaletteScopes.scope(id: "branches")

    controller.open(context: ActionContextSnapshot(), scope: branches)
    XCTAssertEqual(changes, ["branches"])
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "Loading…")

    loaded = true
    facts.loadingScopeIDs = []
    controller.refreshResultsIfOpen()
    XCTAssertEqual(controller.flatRows.count, 1, "Rows arrive without the user typing")

    controller.close()
    XCTAssertEqual(changes, ["branches", nil])
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("bra")
    controller.tab()
    XCTAssertEqual(changes, ["branches", nil, "branches"])
    XCTAssertTrue(controller.backspaceOnEmptyQuery())
    XCTAssertEqual(changes, ["branches", nil, "branches", nil])
  }
}
