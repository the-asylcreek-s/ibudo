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

  func testEmptyOpenYieldsToFieldTaskAndTypingSupersedesPendingOpen() async {
    let search = PendingCommandPaletteLifecycleSearch()
    var synchronousCalls = 0
    let controller = CommandPaletteController(
      searchRows: { _ in synchronousCalls += 1; return [] },
      searchRowsAsync: { query, trigger, publish in
        _ = publish(await search.sections(for: query.rawValue, trigger: trigger), "complete")
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot())
    XCTAssertTrue(controller.isOpen)
    XCTAssertTrue(controller.hasPendingSearch)
    XCTAssertTrue(controller.flatRows.isEmpty)
    XCTAssertEqual(synchronousCalls, 1)
    let openStarted = await search.waitUntilRequested("", count: 1)
    XCTAssertTrue(openStarted)
    let triggers = await search.triggers(for: "")
    XCTAssertEqual(triggers, [.open])

    let fieldTask = Task { @MainActor in controller.updateQuery("typed") }
    await fieldTask.value
    XCTAssertEqual(controller.query, "typed")
    let inputStarted = await search.waitUntilRequested("typed", count: 1)
    XCTAssertTrue(inputStarted)
    await search.resolveNext("", rows: [Self.row(actionID: "test.stale")])
    await search.resolveNext("typed", rows: [Self.row(actionID: "test.current")])
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.selectedRow?.id, Self.row(actionID: "test.current").id)
    XCTAssertEqual(synchronousCalls, 2)
  }

  func testEmptyOpenQueuedReturnSurvivesSourceRefresh() async {
    let search = PendingCommandPaletteLifecycleSearch()
    var dispatched: ActionID?
    let controller = asyncLifecycleController(search: search) { dispatched = $0.id }
    controller.open(context: ActionContextSnapshot())
    let started = await search.waitUntilRequested("", count: 1)
    XCTAssertTrue(started)
    controller.runSelected()
    controller.refreshResultsIfOpen()
    let refreshed = await search.waitUntilRequested("", count: 2)
    XCTAssertTrue(refreshed)
    await search.resolveNext("", rows: [Self.row(actionID: "test.stale")])
    await search.resolveNext("", rows: [Self.row(actionID: "test.current")])
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(dispatched, "test.current")
    XCTAssertFalse(controller.isOpen)
  }

  func testEmptyOpenCannotPublishAfterCloseReopenAndContextChange() async {
    let search = PendingCommandPaletteLifecycleSearch()
    var dispatched: ActionID?
    let controller = asyncLifecycleController(search: search) { dispatched = $0.id }
    controller.open(context: ActionContextSnapshot(focusedWindowID: "old"))
    let started = await search.waitUntilRequested("", count: 1)
    XCTAssertTrue(started)
    controller.runSelected()
    controller.close()
    controller.open(context: ActionContextSnapshot(focusedWindowID: "old"))
    let reopened = await search.waitUntilRequested("", count: 2)
    XCTAssertTrue(reopened)
    controller.runSelected()
    controller.refreshResultsIfOpen(replacingContext: ActionContextSnapshot(focusedWindowID: "new"))
    let replaced = await search.waitUntilRequested("", count: 3)
    XCTAssertTrue(replaced)
    await search.resolveNext("", rows: [Self.row(actionID: "test.closed")])
    await search.resolveNext("", rows: [Self.row(actionID: "test.replaced")])
    await search.resolveNext("", rows: [Self.row(actionID: "test.current")])
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.selectedRow?.id, Self.row(actionID: "test.current").id)
    XCTAssertNil(dispatched)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "new")
  }

  func testSourceRefreshWithEmptySyncReadyPreservesAsyncRowsSelectionAndActionList() async {
    let search = PendingCommandPaletteLifecycleSearch()
    let controller = asyncLifecycleController(search: search) { _ in }
    let first = Self.row(actionID: "test.first")
    let second = Self.snippetLikeRow()

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    let opened = await search.waitUntilRequested("", count: 1)
    XCTAssertTrue(opened)
    await search.resolveNext("", rows: [first, second])
    await controller.waitForPendingSearchForTesting()

    controller.moveSelection(1)
    controller.openActionList()
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    XCTAssertTrue(controller.isActionListOpen)

    controller.refreshResultsIfOpen()
    let refreshed = await search.waitUntilRequested("", count: 1)
    XCTAssertTrue(refreshed)
    // Rows, selection, and open action list must not flash empty while async refresh runs.
    XCTAssertEqual(controller.flatRows.map(\.id), [first.id, second.id])
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    XCTAssertTrue(controller.isActionListOpen)

    await search.resolveNext("", rows: [first, second])
    await controller.waitForPendingSearchForTesting()
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    XCTAssertTrue(controller.isActionListOpen)
  }

  func testRepoRefreshKeepsQuerySelectionAndActionList() {
    let first = Self.row(actionID: "test.first")
    let second = Self.snippetLikeRow()
    let commit = Self.row(actionID: "git.commit")
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { _ in
        // Fresh repo state adds a row ahead of the one the user selected.
        let rows = controller.openedContext?.repo?.hasStagedChanges == true
          ? [commit, first, second] : [first, second]
        return [RootSearchSection(title: "Results", rows: rows)]
      },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot(
      focusedWindowID: "window", repo: RepoActionContext(root: "/repo")))
    controller.updateQuery("git")
    controller.moveSelection(1)
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    controller.openActionList()

    controller.refreshResultsIfOpen(
      updatingRepo: RepoActionContext(root: "/repo", hasStagedChanges: true))

    XCTAssertEqual(controller.query, "git")
    XCTAssertEqual(controller.flatRows.map(\.id), [commit.id, first.id, second.id])
    XCTAssertEqual(controller.selectedRow?.id, second.id)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window")
  }

  private func asyncLifecycleController(
    search: PendingCommandPaletteLifecycleSearch,
    onDispatch: @escaping @MainActor (ActionRequest) -> Void = { _ in }
  ) -> CommandPaletteController {
    CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { query, trigger, publish in
        _ = publish(await search.sections(for: query.rawValue, trigger: trigger), "complete")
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
