@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
extension CommandPaletteControllerTests {
  func testNonemptyQueryShowsSearchingUntilAllSourcesFinishEmpty() async {
    let search = ProgressivePaletteTestSearch()
    let controller = CommandPaletteController(
      searchRows: { _ in [] }, searchRowsAsync: search.run,
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    controller.open(context: ActionContextSnapshot())
    XCTAssertTrue(controller.results.sections.isEmpty)
    controller.updateQuery("unmatched")
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "Searching…")
    XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    XCTAssertTrue(search.requests[0].publish([], "files"))
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "Searching…")
    XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
    XCTAssertTrue(controller.flatRows.isEmpty)
    controller.updateQuery("still unmatched")
    let replacementStarted = await search.waitForRequests(2)
    XCTAssertTrue(replacementStarted)
    search.finish(0)
    await Task.yield()
    XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
    XCTAssertFalse(search.requests[0].publish([], "git"))
    XCTAssertTrue(search.requests[1].publish([], "git"))
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "Searching…")
    XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
    search.finishAll()
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.renderModel.emptyResultsMessage, "No results")
    XCTAssertTrue(controller.results.sections.isEmpty)
    XCTAssertFalse(controller.hasPendingSearch)
  }

  func testQueryDoesNotShowSearchingWhenNoSlowSourceIsExpected() async {
    let search = ProgressivePaletteTestSearch()
    let controller = CommandPaletteController(
      searchRows: { _ in [] }, searchRowsAsync: search.run,
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    controller.expectsSlowSearchSource = { false }
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("unmatched")

    XCTAssertFalse(controller.renderModel.isSearching)
    XCTAssertNotEqual(controller.renderModel.emptyResultsMessage, "Searching…")
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    search.finishAll()
    await controller.waitForPendingSearchForTesting()
  }

  func testClearingQueryRestoresReadyRowsBeforeEnrichmentAndClickDispatches() async {
    let search = ProgressivePaletteTestSearch()
    let recent = Self.row(actionID: "test.recent")
    let typed = Self.row(actionID: "test.typed")
    var dispatched: ActionID?
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: [query.normalized.isEmpty ? recent : typed])]
      }, searchRowsAsync: search.run,
      dispatch: { request, _ in
        dispatched = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }, recordUsage: { _ in })
    controller.open(context: ActionContextSnapshot())
    XCTAssertEqual(controller.selectedRow?.id, recent.id)
    controller.updateQuery("typed")
    XCTAssertEqual(controller.selectedRow?.id, typed.id)
    controller.updateQuery("")
    XCTAssertEqual(controller.selectedRow?.id, recent.id)
    controller.runRow(at: 0, renderedRowID: recent.id)
    XCTAssertEqual(dispatched, recent.actionID)
    search.finishAll()
  }

  func testPartialPublicationPreservesSelectedIdentityAndActionListAcrossReordering() async {
    let search = ProgressivePaletteTestSearch()
    let first = Self.row(actionID: "test.first")
    let selected = Self.snippetLikeRow()
    let inserted = Self.row(actionID: "test.inserted")
    let controller = progressiveController(search: search, rows: [first, selected])
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    controller.moveSelection(1)
    controller.openActionList()
    controller.updateActionListQuery("p")
    controller.selectActionListRow(1)
    XCTAssertTrue(search.publish(0, rows: [inserted, first, selected], phase: "files"))
    XCTAssertEqual(controller.selectedRow?.id, selected.id)
    XCTAssertEqual(controller.selectedIndex, 2)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    XCTAssertTrue(search.publish(0, rows: [selected, inserted, first], phase: "git"))
    XCTAssertEqual(controller.selectedIndex, 0)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertTrue(search.publish(0, rows: [first], phase: "git"))
    XCTAssertFalse(controller.isActionListOpen)
    search.finishAll()
  }

  func testInitialSelectionFollowsRankingUntilUserChoosesEvenTheFirstRow() async {
    let search = ProgressivePaletteTestSearch()
    let weak = Self.row(actionID: "test.weak")
    let best = Self.row(actionID: "test.best")
    let later = Self.row(actionID: "test.later")
    let controller = progressiveController(search: search, rows: [weak])
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    XCTAssertEqual(controller.selectedRow?.id, weak.id)
    XCTAssertTrue(search.publish(0, rows: [best, weak], phase: "git"))
    XCTAssertEqual(controller.selectedRow?.id, best.id)
    controller.moveSelection(.first, pageStep: 5)
    XCTAssertTrue(search.publish(0, rows: [later, best, weak], phase: "files"))
    XCTAssertEqual(controller.selectedRow?.id, best.id)
    XCTAssertEqual(controller.selectedIndex, 1)
    search.finishAll()
  }

  func testPendingEnterConsumesFirstUsablePartialWithoutWaitingForOtherSource() async {
    let search = ProgressivePaletteTestSearch()
    let row = Self.row(actionID: "test.file")
    var dispatched: ActionID?
    let controller = progressiveController(search: search, rows: []) { dispatched = $0 }
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("file")
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    XCTAssertTrue(search.requests[0].publish([], "git"))
    XCTAssertEqual(controller.results.sections.map(\.title), ["Results"])
    controller.runSelected()
    XCTAssertNil(dispatched)
    XCTAssertTrue(search.publish(0, rows: [row], phase: "files"))
    XCTAssertEqual(dispatched, row.actionID)
    XCTAssertFalse(controller.isOpen)
    XCTAssertFalse(search.publish(0, rows: [Self.row(actionID: "test.branch")], phase: "git"))
    search.finishAll()
  }

  func testSameQueryRefreshRetainsAuthoritativeRowsOnFailureAndSuccessfulEmptyRemovesThem() async {
    let search = ProgressivePaletteTestSearch()
    let row = Self.row(actionID: "test.accepted")
    var accepted: [RootSearchSection] = []
    let controller = CommandPaletteController(
      searchRows: { _ in accepted }, searchRowsAsync: search.run,
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    accepted = [RootSearchSection(title: "Results", rows: [row])]
    XCTAssertTrue(search.publish(0, rows: [row], phase: "git"))
    search.finish(0)
    await controller.waitForPendingSearchForTesting()
    controller.refreshResultsIfOpen()
    XCTAssertEqual(controller.selectedRow?.id, row.id)
    let refreshStarted = await search.waitForRequests(2)
    XCTAssertTrue(refreshStarted)
    // Failed or cancelled enrichment does not publish an authoritative replacement.
    search.finish(1)
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.selectedRow?.id, row.id)
    controller.refreshResultsIfOpen()
    let nextStarted = await search.waitForRequests(3)
    XCTAssertTrue(nextStarted)
    XCTAssertTrue(search.publish(2, rows: [], phase: "git"))
    XCTAssertTrue(controller.flatRows.isEmpty)
    search.finishAll()
  }

  func testSynchronousRefreshRemovesDeletedReadyRowAndConsumesPendingEnter() async {
    let search = ProgressivePaletteTestSearch()
    let row = Self.row(actionID: "test.ready")
    var ready = [row]
    var dispatched: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: ready)] },
      searchRowsAsync: search.run,
      dispatch: { request, _ in
        dispatched = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }, recordUsage: { _ in })
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    ready = []
    controller.refreshResultsIfOpen()
    XCTAssertTrue(controller.flatRows.isEmpty)
    controller.runSelected()
    ready = [row]
    controller.refreshResultsIfOpen()
    XCTAssertEqual(dispatched, row.actionID)
    XCTAssertFalse(controller.isOpen)
    search.finishAll()
  }

  func testRejectedReadyActivationStillStartsEnrichment() async {
    let search = ProgressivePaletteTestSearch()
    let readyRow = Self.row(actionID: "test.unavailable")
    let enriched = Self.row(actionID: "test.enriched")
    var ready: [RootSearchRow] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: ready)] },
      searchRowsAsync: search.run,
      dispatch: { _, _ in
        .unavailable(ActionUnavailable(reason: "Unavailable", diagnosticCode: "unavailable"))
      }, recordUsage: { _ in })
    let refusals = PaletteRefusals(controller)
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    controller.runSelected()
    ready = [readyRow]
    controller.refreshResultsIfOpen()
    let refreshed = await search.waitForRequests(2)
    XCTAssertTrue(refreshed)
    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(refusals.last, "Unavailable")
    XCTAssertTrue(search.publish(1, rows: [readyRow, enriched], phase: "files"))
    XCTAssertEqual(controller.flatRows.map(\.id), [readyRow.id, enriched.id])
    search.finishAll()
  }

  func testEveryPartialRejectsOldQueryContextSessionAndSourceIdentity() async {
    let search = ProgressivePaletteTestSearch()
    var source = "repo-a"
    var publications: [String] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [] }, searchRowsAsync: search.run,
      searchSourceIdentity: { source },
      searchTrace: { _, phase, result, _, _ in publications.append("\(phase):\(result)") },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    let row = Self.row(actionID: "test.stale")
    controller.open(context: ActionContextSnapshot())
    var started = await search.waitForRequests(1)
    XCTAssertTrue(started)
    controller.updateQuery("changed")
    started = await search.waitForRequests(2)
    XCTAssertTrue(started)
    XCTAssertFalse(search.publish(0, rows: [row], phase: "git"))
    controller.refreshResultsIfOpen(
      replacingContext: ActionContextSnapshot(focusedWindowID: "other"))
    started = await search.waitForRequests(3)
    XCTAssertTrue(started)
    XCTAssertFalse(search.publish(1, rows: [row], phase: "files"))
    source = "repo-b"
    XCTAssertFalse(search.publish(2, rows: [row], phase: "git"))
    controller.close()
    controller.open(context: ActionContextSnapshot())
    XCTAssertFalse(search.publish(2, rows: [row], phase: "files"))
    XCTAssertTrue(controller.flatRows.isEmpty)
    XCTAssertEqual(publications.filter { $0.hasSuffix(":discarded") }.count, 4)
    controller.close()
    search.finishAll()
  }

  private func progressiveController(
    search: ProgressivePaletteTestSearch, rows: [RootSearchRow],
    dispatched: @escaping (ActionID) -> Void = { _ in }
  ) -> CommandPaletteController {
    CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: rows)] },
      searchRowsAsync: search.run,
      dispatch: { request, _ in
        dispatched(request.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }, recordUsage: { _ in })
  }
}

@MainActor
private final class ProgressivePaletteTestSearch {
  struct Request {
    let publish: CommandPaletteSearchPublication
    var continuation: CheckedContinuation<Void, Never>?
  }
  var requests: [Request] = []

  func run(
    _ query: RootSearchQuery, _ trigger: CommandPaletteSearchTrigger,
    _ publish: @escaping CommandPaletteSearchPublication
  ) async {
    await withCheckedContinuation { requests.append(Request(publish: publish, continuation: $0)) }
  }

  func waitForRequests(_ count: Int) async -> Bool {
    for _ in 0..<100 {
      if requests.count >= count { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func publish(_ index: Int, rows: [RootSearchRow], phase: String) -> Bool {
    guard requests.indices.contains(index) else { return false }
    return requests[index].publish([RootSearchSection(title: "Results", rows: rows)], phase)
  }

  func finish(_ index: Int) {
    requests[index].continuation?.resume()
    requests[index].continuation = nil
  }

  func finishAll() { for index in requests.indices { finish(index) } }
}
