import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension CommandPaletteControllerTests {
  func testLateResultAfterCloseAndReopenCannotPublishIntoNewSession() async {
    let search = PendingCommandPaletteLifecycleSearch()
    let old = Self.row(actionID: "test.old")
    let current = Self.row(actionID: "test.current")
    let controller = asyncLifecycleController(search: search)

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window"))
    controller.updateQuery("same")
    let oldStarted = await search.waitUntilRequested("same", count: 1)
    XCTAssertTrue(oldStarted)

    controller.close()
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window"))
    controller.updateQuery("same")
    let currentStarted = await search.waitUntilRequested("same", count: 2)
    XCTAssertTrue(currentStarted)

    await search.resolveNext("same", rows: [old])
    await Task.yield()
    XCTAssertNotEqual(controller.selectedRow?.id, old.id)

    await search.resolveNext("same", rows: [current])
    let currentPublished = await waitForAsyncLifecycle { controller.selectedRow?.id == current.id }
    XCTAssertTrue(currentPublished)
  }

  func testSourceRefreshSupersedesOlderGenerationAndPreservesQueuedReturn() async {
    let search = PendingCommandPaletteLifecycleSearch()
    let old = Self.row(actionID: "test.old")
    let current = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = asyncLifecycleController(search: search) { request in
      dispatchedActionID = request.id
    }

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window"))
    controller.updateQuery("same")
    let inputStarted = await search.waitUntilRequested("same", count: 1)
    XCTAssertTrue(inputStarted)
    controller.runSelected()

    controller.refreshResultsIfOpen()
    let refreshStarted = await search.waitUntilRequested("same", count: 2)
    XCTAssertTrue(refreshStarted)
    let triggers = await search.triggers(for: "same")
    XCTAssertEqual(triggers, [.input, .sourceRefresh])

    await search.resolveNext("same", rows: [old])
    await Task.yield()
    XCTAssertNil(dispatchedActionID)

    await search.resolveNext("same", rows: [current])
    let currentDispatched = await waitForAsyncLifecycle { dispatchedActionID == "test.current" }
    XCTAssertTrue(currentDispatched)
  }

  func testReplacingContextRevokesQueuedReturnAndRejectsOlderResult() async {
    let search = PendingCommandPaletteLifecycleSearch()
    let old = Self.row(actionID: "test.old")
    let current = Self.row(actionID: "test.current")
    var dispatchedActionID: ActionID?
    let controller = asyncLifecycleController(search: search) { request in
      dispatchedActionID = request.id
    }

    controller.open(context: ActionContextSnapshot(focusedWindowID: "old-window"))
    controller.updateQuery("same")
    let oldStarted = await search.waitUntilRequested("same", count: 1)
    XCTAssertTrue(oldStarted)
    controller.runSelected()

    controller.refreshResultsIfOpen(
      replacingContext: ActionContextSnapshot(focusedWindowID: "new-window")
    )
    let currentStarted = await search.waitUntilRequested("same", count: 2)
    XCTAssertTrue(currentStarted)

    await search.resolveNext("same", rows: [old])
    await Task.yield()
    XCTAssertNotEqual(controller.selectedRow?.id, old.id)

    await search.resolveNext("same", rows: [current])
    let currentPublished = await waitForAsyncLifecycle { controller.selectedRow?.id == current.id }
    XCTAssertTrue(currentPublished)
    XCTAssertNil(dispatchedActionID)
    XCTAssertTrue(controller.isOpen)
  }

  func testEmptyQueryRemainsSynchronousWhenAsyncSearchIsConfigured() async {
    let search = PendingCommandPaletteLifecycleSearch()
    let initial = Self.row(actionID: "test.initial")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [initial])] },
      searchRowsAsync: { query, trigger in
        await search.sections(for: query.rawValue, trigger: trigger)
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())

    XCTAssertEqual(controller.selectedRow?.id, initial.id)
    let requestCount = await search.requestCount
    XCTAssertEqual(requestCount, 0)
  }

  private func asyncLifecycleController(
    search: PendingCommandPaletteLifecycleSearch,
    onDispatch: @escaping @MainActor (ActionRequest) -> Void = { _ in }
  ) -> CommandPaletteController {
    CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, trigger in
        await search.sections(for: query.rawValue, trigger: trigger)
      },
      dispatch: { request, _ in
        onDispatch(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )
  }

  private func waitForAsyncLifecycle(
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

private actor PendingCommandPaletteLifecycleSearch {
  private struct Request {
    let trigger: CommandPaletteSearchTrigger
    let continuation: CheckedContinuation<[RootSearchSection], Never>
  }

  private var requests: [String: [Request]] = [:]
  private(set) var requestCount = 0

  func sections(
    for query: String,
    trigger: CommandPaletteSearchTrigger
  ) async -> [RootSearchSection] {
    requestCount += 1
    return await withCheckedContinuation { continuation in
      requests[query, default: []].append(
        Request(trigger: trigger, continuation: continuation)
      )
    }
  }

  func waitUntilRequested(_ query: String, count: Int) async -> Bool {
    for _ in 0..<100 {
      if requests[query, default: []].count >= count {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return requests[query, default: []].count >= count
  }

  func resolveNext(_ query: String, rows: [RootSearchRow]) {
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
