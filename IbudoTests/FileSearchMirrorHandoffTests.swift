import Foundation
import IbudoCommands
import IbudoCore
@testable import IbudoServices
import XCTest

@testable import IbudoAppShell

/// Structure, not timing: main-actor search state holds a count and a revision, and the paths go
/// to the mirror.
@MainActor
final class FileSearchMirrorHandoffTests: XCTestCase {
  func testIndexApplyHandsTheSnapshotToTheMirrorInsteadOfProcessingItOnMain() async throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    _ = model.retarget(rootIdentity: root)
    let records = Self.records(count: 100_000)
    let revisionBefore = model.mirrorRevision

    XCTAssertTrue(
      model.applyIndexResult(
        root: root, status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
        records: records))

    // Nothing was awaited yet: main took the count only, and the mirror has not run.
    XCTAssertEqual(model.recordCount, records.count)
    XCTAssertEqual(model.mirrorRevision, revisionBefore)

    let mirror = await model.settledMirror()
    XCTAssertGreaterThan(model.mirrorRevision, revisionBefore)
    let result = try await mirror.query(FileSearchQuery(rawText: "File99999"), limit: 5)
    XCTAssertEqual(result.revision, model.mirrorRevision)
    XCTAssertEqual(result.results.first?.record.basename, "File99999.swift")
  }

  func testMainActorModelStateHoldsNoPathList() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let held = Mirror(reflecting: model).children.filter {
      String(describing: type(of: $0.value)).contains("FileSearchRecord")
    }
    XCTAssertTrue(held.isEmpty, "Held path lists: \(held.map { $0.label ?? "?" })")
  }

  func testSnapshotsReachTheMirrorInOrder() async throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    _ = model.retarget(rootIdentity: root)
    let first = try [searchRecord(rootPath: "/workspace", path: "/workspace/First.swift")]
    let second = try [searchRecord(rootPath: "/workspace", path: "/workspace/Second.swift")]

    _ = model.applyIndexResult(root: root, status: .ready(.init(indexedCount: 1)), records: first)
    _ = model.applyIndexResult(root: root, status: .ready(.init(indexedCount: 1)), records: second)

    let mirror = await model.settledMirror()
    let result = try await mirror.query(FileSearchQuery(rawText: ""), limit: 10)
    XCTAssertEqual(result.results.map(\.record.basename), ["Second.swift"])
  }

  func testPaletteObservationRefreshesWhenTheMirrorRevisionChanges() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let store = harness.store()
    let context = actionContext()
    await store.reconcileSelectedTab(
      context: context, fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"], revalidateActiveQueryAfterSnapshot: false)
    let model = try XCTUnwrap(store.model(for: "tab-1"))
    let root = try XCTUnwrap(model.rootIdentity)
    let status = FileSearchIndexStatus.ready(FileSearchIndexSummary(indexedCount: 1))
    let first = try [searchRecord(rootPath: "/workspace", path: "/workspace/One.swift")]
    let second = try [searchRecord(rootPath: "/workspace", path: "/workspace/Two.swift")]
    model.publishStored(root: root, status: status, records: first)
    _ = await model.settledMirror()

    let searches = SearchCounter()
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      searchRowsAsync: { _, _, publish in
        searches.increment()
        _ = publish([], "complete")
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in }
    )
    FileSearchPaletteObservation(controller: controller, fileSearchRuntimeStore: store).start()
    controller.open(context: context)
    await controller.waitForPendingSearchForTesting()
    let before = searches.value

    // Same status and root: only the mirror's revision tells the palette new paths arrived.
    model.publishStored(root: root, status: status, records: second)
    _ = await model.settledMirror()
    for _ in 0..<500 where searches.value == before {
      try await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertGreaterThan(searches.value, before)
    controller.close()
  }

  func testNewPaletteSessionRescansLocalRootWhenNothingReportsChanges() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileSelectedTab(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"], revalidateActiveQueryAfterSnapshot: false)

    store.requestIndex(tabID: "tab-1", paletteSessionID: 1)
    await harness.settle(store)
    store.requestIndex(tabID: "tab-1", paletteSessionID: 1)
    await harness.settle(store)
    var scans = await harness.scanStartRootPaths().count
    XCTAssertEqual(scans, 1, "Another keystroke of the same session must not rescan.")

    store.requestIndex(tabID: "tab-1", paletteSessionID: 2)
    await harness.settle(store)
    scans = await harness.scanStartRootPaths().count
    XCTAssertEqual(scans, 2, "Nothing reports changes, so a new session rescans.")
  }

  func testNewPaletteSessionKeepsALocalIndexTheFeedKeepsCurrent() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.rebuildFeed = FileSearchIndexFeedToken(generation: "g", cursor: 1)
    harness.feedChanges = { _, _ in
      try await Task.sleep(for: .seconds(60))
      throw CancellationError()
    }
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileSelectedTab(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"], revalidateActiveQueryAfterSnapshot: false)

    store.requestIndex(tabID: "tab-1", paletteSessionID: 1)
    await harness.settle(store)
    store.requestIndex(tabID: "tab-1", paletteSessionID: 2)
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths().count
    XCTAssertEqual(scans, 1, "A live feed keeps the index current.")
  }

  private static func records(count: Int) -> [FileSearchRecord] {
    (0..<count).map { index in
      let relative = "pkg\(index % 500)/dir\(index % 37)/File\(index).swift"
      return FileSearchRecord(
        validatedRootPath: "/workspace", absolutePath: "/workspace/\(relative)",
        relativePath: relative, basename: "File\(index).swift", kind: .file,
        isHidden: false, isStaticNoise: false)
    }
  }
}

private final class SearchCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
