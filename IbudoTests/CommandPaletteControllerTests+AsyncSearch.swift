import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension CommandPaletteControllerTests {
  func testReadyRowsAreVisibleAndExecutableWhileEnrichmentIsBlocked() async {
    let search = PendingCommandPaletteSearch()
    let recent = Self.row(actionID: "test.recent")
    var dispatched: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Recents", rows: [recent])] },
      searchRowsAsync: { query, trigger, publish in
        _ = publish(await search.sections(for: query.rawValue, trigger: trigger), "complete")
      },
      dispatch: { request, _ in
        dispatched = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot())
    XCTAssertEqual(controller.selectedRow?.id, recent.id)
    let started = await search.waitUntilRequested("")
    XCTAssertTrue(started)
    controller.runSelected()
    XCTAssertEqual(dispatched, "test.recent")
    await search.resolve("", rows: [])
  }

  func testSourceRefreshPreservesActionListUntilChangedActionsArePublished() async {
    let search = PendingCommandPaletteSearch()
    let row = Self.snippetLikeRow()
    var accepted: [RootSearchSection] = []
    let controller = CommandPaletteController(
      searchRows: { _ in accepted },
      searchRowsAsync: { query, trigger, publish in
        let sections = await search.sections(for: query.rawValue, trigger: trigger)
        if publish(sections, "complete") { accepted = sections }
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("notes")
    let initialRequested = await search.waitUntilRequested("notes")
    XCTAssertTrue(initialRequested)
    await search.resolve("notes", rows: [row])
    await controller.waitForPendingSearchForTesting()
    controller.openActionList()
    controller.updateActionListQuery("p")
    controller.selectActionListRow(1)

    controller.refreshResultsIfOpen()
    XCTAssertTrue(controller.isActionListOpen)
    let refreshRequested = await search.waitUntilRequested("notes")
    XCTAssertTrue(refreshRequested)
    await search.resolve("notes", rows: [row])
    await controller.waitForPendingSearchForTesting()

    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])

    controller.refreshResultsIfOpen()
    let changedRefreshRequested = await search.waitUntilRequested("notes")
    XCTAssertTrue(changedRefreshRequested)
    let changed = RootSearchRow(
      id: row.id, kind: row.kind, title: row.title, subtitle: row.subtitle,
      category: row.category, typeLabel: row.typeLabel, actionID: row.actionID,
      shortcutLabel: row.shortcutLabel, primaryAction: row.primaryAction,
      secondaryActions: []
    )
    await search.resolve("notes", rows: [changed])
    await controller.waitForPendingSearchForTesting()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertTrue(controller.actionListActions.isEmpty)
  }

  func testAsyncSearchPublishesOnlyLatestQueryGeneration() async {
    let search = PendingCommandPaletteSearch()
    let initial = Self.row(actionID: "test.initial")
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [initial])] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    let openStarted = await search.waitUntilRequested("")
    XCTAssertTrue(openStarted)
    await search.resolve("", rows: [initial])
    await controller.waitForPendingSearchForTesting()
    controller.updateQuery("first")

    XCTAssertEqual(controller.query, "first")
    XCTAssertEqual(controller.selectedRow?.id, initial.id)
    let firstStarted = await search.waitUntilRequested("first")
    XCTAssertTrue(firstStarted)

    controller.updateQuery("second")
    let secondStarted = await search.waitUntilRequested("second")
    XCTAssertTrue(secondStarted)
    await search.resolve("first", rows: [first])
    await Task.yield()

    XCTAssertEqual(controller.selectedRow?.id, initial.id)

    await search.resolve("second", rows: [second])
    let secondPublished = await waitUntil { controller.selectedRow?.id == second.id }
    XCTAssertTrue(secondPublished)
  }

  func testDifferentQueryClearsAcceptedRowsBeforeNextResultIsReady() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("first")
    let firstStarted = await search.waitUntilRequested("first")
    XCTAssertTrue(firstStarted)
    await search.resolve("first", rows: [first])
    let firstPublished = await waitUntil { controller.selectedRow?.id == first.id }
    XCTAssertTrue(firstPublished)

    controller.updateQuery("second")
    let secondStarted = await search.waitUntilRequested("second")
    XCTAssertTrue(secondStarted)

    XCTAssertNil(controller.selectedRow)

    await search.resolve("second", rows: [second])
    let secondPublished = await waitUntil { controller.selectedRow?.id == second.id }
    XCTAssertTrue(secondPublished)
  }

  func testEquivalentQueryReusesAcceptedSearchResults() async {
    let search = PendingCommandPaletteSearch()
    let result = Self.row(actionID: "test.result")
    let redundant = Self.row(actionID: "test.redundant")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("connect")
    let searchStarted = await search.waitUntilRequested("connect")
    XCTAssertTrue(searchStarted)
    await search.resolve("connect", rows: [result])
    let resultPublished = await waitUntil { controller.selectedRow?.id == result.id }
    XCTAssertTrue(resultPublished)

    controller.updateQuery("connect ")
    await Task.yield()

    XCTAssertEqual(controller.query, "connect ")
    XCTAssertEqual(controller.selectedRow?.id, result.id)
    XCTAssertFalse(controller.hasPendingSearch)
    let redundantRequestCount = await search.requestCount(for: "connect ")
    XCTAssertEqual(redundantRequestCount, 0)

    await search.resolve("connect ", rows: [redundant])
  }

  func testEquivalentQueryClearsFeedbackWithoutChangingResultsOrSelection() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    var accepted: [RootSearchSection] = []
    let controller = CommandPaletteController(
      searchRows: { _ in accepted },
      searchRowsAsync: { query, _, publish in
        let sections = await search.sections(for: query.rawValue)
        if publish(sections, "complete") { accepted = sections }
      },
      dispatch: { _, _ in
        .unavailable(
          ActionUnavailable(reason: "Action unavailable.", diagnosticCode: "action_unavailable"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("connect")
    let searchStarted = await search.waitUntilRequested("connect")
    XCTAssertTrue(searchStarted)
    await search.resolve("connect", rows: [first, second])
    let resultsPublished = await waitUntil { controller.flatRows.count == 2 }
    XCTAssertTrue(resultsPublished)
    controller.moveSelection(1)
    controller.runSelected()
    XCTAssertEqual(controller.feedback, "Action unavailable.")

    controller.updateQuery("connect ")

    XCTAssertNil(controller.feedback)
    XCTAssertEqual(controller.flatRows.map(\.id), [first.id, second.id])
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    let redundantRequestCount = await search.requestCount(for: "connect ")
    XCTAssertEqual(redundantRequestCount, 0)
    controller.close()
    await search.resolve("connect", rows: [first, second])
  }

  func testEquivalentQueryAllowsPendingSearchToPublish() async {
    let search = PendingCommandPaletteSearch()
    let result = Self.row(actionID: "test.result")
    let redundant = Self.row(actionID: "test.redundant")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("connect")
    let searchStarted = await search.waitUntilRequested("connect")
    XCTAssertTrue(searchStarted)

    controller.updateQuery("connect ")
    await Task.yield()

    let redundantRequestCount = await search.requestCount(for: "connect ")
    XCTAssertEqual(redundantRequestCount, 0)

    await search.resolve("connect", rows: [result])
    await search.resolve("connect ", rows: [redundant])
    let resultPublished = await waitUntil {
      controller.selectedRow?.id == result.id || controller.selectedRow?.id == redundant.id
    }

    XCTAssertTrue(resultPublished)
    XCTAssertEqual(controller.query, "connect ")
    XCTAssertEqual(controller.selectedRow?.id, result.id)
  }

  func testEquivalentQueryRevokesQueuedReturnWhilePendingResultStillPublishes() async {
    let search = PendingCommandPaletteSearch()
    let result = Self.row(actionID: "test.result")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("connect")
    let searchStarted = await search.waitUntilRequested("connect")
    XCTAssertTrue(searchStarted)
    controller.runSelected()

    controller.updateQuery("connect ")
    await search.resolve("connect", rows: [result])
    let resultPublished = await waitUntil { controller.selectedRow?.id == result.id }

    XCTAssertTrue(resultPublished)
    XCTAssertNil(dispatchedActionID)
    XCTAssertTrue(controller.isOpen)
  }

  func testDifferentQueryRevokesQueuedReturn() async {
    let search = PendingCommandPaletteSearch()
    let stale = Self.row(actionID: "test.stale")
    let current = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("stale")
    let staleSearchStarted = await search.waitUntilRequested("stale")
    XCTAssertTrue(staleSearchStarted)
    controller.runSelected()

    controller.updateQuery("current")
    let currentSearchStarted = await search.waitUntilRequested("current")
    XCTAssertTrue(currentSearchStarted)
    await search.resolve("stale", rows: [stale])
    await search.resolve("current", rows: [current])
    let currentPublished = await waitUntil { controller.selectedRow?.id == current.id }

    XCTAssertTrue(currentPublished)
    XCTAssertNil(dispatchedActionID)
    XCTAssertTrue(controller.isOpen)
  }

  func testReturnDuringAsyncSearchDispatchesAcceptedCurrentResult() async {
    let search = PendingCommandPaletteSearch()
    let result = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("current")
    let searchStarted = await search.waitUntilRequested("current")
    XCTAssertTrue(searchStarted)

    controller.runSelected()
    XCTAssertNil(dispatchedActionID)

    await search.resolve("current", rows: [result])
    let dispatched = await waitUntil { dispatchedActionID == "test.current" }
    XCTAssertTrue(dispatched)
    XCTAssertFalse(controller.isOpen)
  }

  func testReturnDoesNotDispatchRetainedRowWhileNextSearchIsPending() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("first")
    let firstStarted = await search.waitUntilRequested("first")
    XCTAssertTrue(firstStarted)
    await search.resolve("first", rows: [first])
    let firstPublished = await waitUntil { controller.selectedRow?.id == first.id }
    XCTAssertTrue(firstPublished)

    controller.updateQuery("second")
    let secondStarted = await search.waitUntilRequested("second")
    XCTAssertTrue(secondStarted)
    controller.runSelected()

    XCTAssertNil(dispatchedActionID)

    await search.resolve("second", rows: [second])
    let currentDispatched = await waitUntil { dispatchedActionID == "test.second" }
    XCTAssertTrue(currentDispatched)
  }

  func testPointerActivationDoesNotQueueRetainedRowWhileNextSearchIsPending() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, trigger, publish in
        _ = publish(await search.sections(for: query.rawValue, trigger: trigger), "complete")
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("first")
    let firstStarted = await search.waitUntilRequested("first")
    XCTAssertTrue(firstStarted)
    await search.resolve("first", rows: [first])
    let firstPublished = await waitUntil { controller.selectedRow?.id == first.id }
    XCTAssertTrue(firstPublished)

    controller.updateQuery("second")
    let secondStarted = await search.waitUntilRequested("second")
    XCTAssertTrue(secondStarted)
    controller.runRow(at: 0, renderedRowID: first.id)

    await search.resolve("second", rows: [second])
    let secondPublished = await waitUntil { controller.selectedRow?.id == second.id }
    XCTAssertTrue(secondPublished)
    XCTAssertNil(dispatchedActionID)
    XCTAssertTrue(controller.isOpen)
  }

  func testPointerActivationRejectsStaleRenderedRowIdentity() {
    let stale = Self.row(actionID: "test.stale")
    let current = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: query.rawValue.isEmpty ? [stale] : [current])]
      },
      dispatch: { request, _ in
        dispatchedActionID = request.id
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("current")
    controller.runRow(at: 0, renderedRowID: stale.id)

    XCTAssertEqual(controller.selectedRow?.id, current.id)
    XCTAssertNil(dispatchedActionID)
    XCTAssertTrue(controller.isOpen)
  }

  func testActionListDoesNotOpenForRetainedRowWhileNextSearchIsPending() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.snippetLikeRow()
    let second = Self.row(actionID: "test.second")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _, publish in
        _ = publish(await search.sections(for: query.rawValue), "complete")
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("first")
    let firstStarted = await search.waitUntilRequested("first")
    XCTAssertTrue(firstStarted)
    await search.resolve("first", rows: [first])
    let firstPublished = await waitUntil { controller.selectedRow?.id == first.id }
    XCTAssertTrue(firstPublished)

    controller.updateQuery("second")
    let secondStarted = await search.waitUntilRequested("second")
    XCTAssertTrue(secondStarted)
    controller.openActionList()

    XCTAssertFalse(controller.isActionListOpen)

    await search.resolve("second", rows: [second])
  }

  private func waitUntil(
    _ condition: @escaping @MainActor () -> Bool
  ) async -> Bool {
    for _ in 0..<100 {
      if condition() {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

private actor PendingCommandPaletteSearch {
  private struct Request {
    let trigger: CommandPaletteSearchTrigger
    let continuation: CheckedContinuation<[RootSearchSection], Never>
  }

  private var requests: [String: [Request]] = [:]

  func sections(
    for query: String,
    trigger: CommandPaletteSearchTrigger = .input
  ) async -> [RootSearchSection] {
    await withCheckedContinuation { continuation in
      requests[query, default: []].append(
        Request(trigger: trigger, continuation: continuation)
      )
    }
  }

  func waitUntilRequested(_ query: String, count: Int = 1) async -> Bool {
    for _ in 0..<100 {
      if requests[query, default: []].count >= count {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return requests[query, default: []].count >= count
  }

  func resolve(_ query: String, rows: [RootSearchRow]) {
    guard var pending = requests[query], !pending.isEmpty else {
      return
    }
    let request = pending.removeFirst()
    requests[query] = pending
    request.continuation.resume(
      returning: [RootSearchSection(title: "Results", rows: rows)]
    )
  }

  func triggers(for query: String) -> [CommandPaletteSearchTrigger] {
    requests[query, default: []].map(\.trigger)
  }

  func requestCount(for query: String) -> Int {
    requests[query, default: []].count
  }
}
