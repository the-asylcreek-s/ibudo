import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension CommandPaletteControllerTests {
  func testAsyncSearchPublishesOnlyLatestQueryGeneration() async {
    let search = PendingCommandPaletteSearch()
    let initial = Self.row(actionID: "test.initial")
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [initial])] },
      searchRowsAsync: { query, _ in await search.sections(for: query.rawValue) },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.dispatch")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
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

  func testAsyncSearchRetainsAcceptedRowsUntilNextResultIsReady() async {
    let search = PendingCommandPaletteSearch()
    let first = Self.row(actionID: "test.first")
    let second = Self.row(actionID: "test.second")
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _ in await search.sections(for: query.rawValue) },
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

    XCTAssertEqual(controller.selectedRow?.id, first.id)

    await search.resolve("second", rows: [second])
    let secondPublished = await waitUntil { controller.selectedRow?.id == second.id }
    XCTAssertTrue(secondPublished)
  }

  func testReturnDuringAsyncSearchDispatchesAcceptedCurrentResult() async {
    let search = PendingCommandPaletteSearch()
    let result = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, _ in await search.sections(for: query.rawValue) },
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
      searchRowsAsync: { query, _ in await search.sections(for: query.rawValue) },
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
      searchRowsAsync: { query, trigger in
        await search.sections(for: query.rawValue, trigger: trigger)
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
      searchRowsAsync: { query, _ in await search.sections(for: query.rawValue) },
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
}
