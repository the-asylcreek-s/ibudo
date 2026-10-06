import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testOpenPaletteFileSearchObservationReleasesRuntimeStore() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let harness = FileSearchRuntimeHarness()
    let context = actionContext(localCWD: rootURL.path)
    let rootContext = try fileTreeRootContext(rootPath: rootURL.path)
    let record = try searchRecord(
      rootPath: rootURL.path,
      path: rootURL.appendingPathComponent("Tracked.swift").path
    )
    harness.storedSnapshots[rootURL.path] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )

    weak var releasedStore: FileSearchRuntimeStore?
    weak var releasedController: CommandPaletteController?
    var store: FileSearchRuntimeStore? = harness.store()
    var controller: CommandPaletteController? = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { _, _, publish in _ = publish([], "complete") },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )

    do {
      let activeStore = try XCTUnwrap(store)
      let activeController = try XCTUnwrap(controller)
      await activeStore.reconcileSelectedTab(
        context: context,
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: [rootContext.workspaceTabID]
      )
      let model = try XCTUnwrap(activeStore.model(for: rootContext.workspaceTabID))
      for _ in 0..<100 where model.rootSearchCandidateRecordCache.isEmpty {
        try? await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertEqual(model.rootSearchCandidateRecordCache, [record])
      FileSearchPaletteObservation(
        controller: activeController,
        fileSearchRuntimeStore: activeStore
      ).start()
      activeController.open(context: context)
      await Task.yield()

      releasedStore = activeStore
      releasedController = activeController
    }
    store = nil
    controller = nil

    for _ in 0..<100 where releasedStore != nil || releasedController != nil {
      try? await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertNil(releasedStore)
    XCTAssertNil(releasedController)
  }
}
