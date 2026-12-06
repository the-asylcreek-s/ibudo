import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionBatchApplierTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 10)

  /// Two tabs with one terminal each. Every store built here has the same ids.
  private func makeStore() -> WorkspaceStore {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/repo", now: start)
    store.selectedTabStore.createTab(select: false, now: start)
    return store
  }

  private func rows(of store: WorkspaceStore, at date: Date) throws -> SessionRowSnapshot {
    try SessionSnapshotProjection().snapshot(from: store, selectedWindowID: "window", now: date)
  }

  private func applier(for store: WorkspaceStore, mirroring rows: SessionRowSnapshot)
    -> SessionBatchApplier
  {
    let applier = SessionBatchApplier(
      workspaceStore: store,
      planner: SessionRestorePlanner(defaultTerminalCWD: "/repo", usesReportedCWDForRelaunch: false)
    )
    applier.mirror = SessionRowMirror(snapshot: rows, sequence: 1, sessionRevision: "r1")
    return applier
  }

  /// The pane and layout rows that differ between two snapshots.
  private func paneBatch(from old: SessionRowSnapshot, to new: SessionRowSnapshot)
    -> SessionRowBatch
  {
    let stamp = Date.distantPast
    return SessionRowBatch(
      sequence: 2, sessionRevision: "r2",
      paneTabs: new.paneTabs.filter { row in
        !old.paneTabs.contains { $0.withUpdatedAt(stamp) == row.withUpdatedAt(stamp) }
      },
      layoutSnapshots: new.layoutSnapshots.filter { row in
        !old.layoutSnapshots.contains { $0.withUpdatedAt(stamp) == row.withUpdatedAt(stamp) }
      })
  }

  private func applied(_ outcome: SessionBatchOutcome) throws -> SessionBatchResult {
    guard case .applied(let result) = outcome else {
      XCTFail("expected applied, got \(outcome)")
      throw CancellationError()
    }
    return result
  }

  func testPaneAndLayoutRowsChangeOnlyThatTab() throws {
    let writer = makeStore()
    let old = try rows(of: writer, at: start)
    let created = writer.selectedTabStore.createLocalTerminalPane(in: "tab-1", now: start + 1)
    guard case .created(let newPaneID) = created else { return XCTFail("pane not created") }
    let batch = paneBatch(from: old, to: try rows(of: writer, at: start + 1))
    XCTAssertEqual(batch.paneTabs.count, 1)

    let viewer = makeStore()
    let otherBefore = viewer.selectedTabStore.tabs[1]
    let applier = applier(for: viewer, mirroring: old)
    let result = try applied(applier.apply(batch))

    XCTAssertEqual(result.changedTabs, ["tab-1"])
    XCTAssertEqual(result.panes.inserted.map(\.content.id), [newPaneID])
    XCTAssertTrue(result.panes.removed.isEmpty)
    XCTAssertEqual(viewer.selectedTabStore.tabs[0].paneContents.last?.id, newPaneID)
    XCTAssertEqual(
      viewer.selectedTabStore.tabs[0].layoutState.slotRecords.flatMap(\.contentIDs).last, newPaneID)
    XCTAssertEqual(viewer.selectedTabStore.tabs[1], otherBefore)
    XCTAssertEqual(applier.mirror.sequence, 2)
  }

  func testUnsupportedPaneKindAppliesWithWarning() throws {
    let writer = makeStore()
    let old = try rows(of: writer, at: start)
    let template = try XCTUnwrap(old.paneTabs.first { $0.workspaceTabID == "tab-1" })
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(template.payload.utf8)) as? [String: Any])
    payload["paneContentID"] = "pane-captured"
    payload["kind"] = PaneKind.capturedPanel.rawValue
    payload["terminalContext"] = nil
    let row = SessionPaneTabRow(
      id: "pane-captured", workspaceTabID: "tab-1", position: 2,
      kind: PaneKind.capturedPanel.rawValue,
      payload: String(
        decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
        as: UTF8.self),
      updatedAt: start + 1)

    let viewer = makeStore()
    let applier = applier(for: viewer, mirroring: old)
    let result = try applied(
      applier.apply(SessionRowBatch(sequence: 2, sessionRevision: "r2", paneTabs: [row])))

    XCTAssertTrue(result.warnings.contains { $0.code == "unsupported_pane_kind" })
    XCTAssertTrue(result.panes.inserted.isEmpty)
    XCTAssertEqual(viewer.selectedTabStore.tabs[0].paneContents.count, 1)
  }

  func testPreviewScrollSurvivesBatch() throws {
    let location = try LocalFileLocation(path: "/repo/a.txt")
    let writer = makeStore()
    writer.selectedTabStore.createOrFocusLocalFilePreviewPane(location: location, in: "tab-1")
    let old = try rows(of: writer, at: start)
    writer.selectedTabStore.createLocalTerminalPane(in: "tab-1", now: start + 1)
    let batch = paneBatch(from: old, to: try rows(of: writer, at: start + 1))

    let viewer = makeStore()
    viewer.selectedTabStore.createOrFocusLocalFilePreviewPane(
      context: FilePreviewPaneContext(
        location: location, scroll: FilePreviewScrollPosition(line: 9)),
      in: "tab-1")
    let result = try applied(applier(for: viewer, mirroring: old).apply(batch))

    XCTAssertEqual(result.changedTabs, ["tab-1"])
    let tab = viewer.selectedTabStore.tabs[0]
    XCTAssertEqual(tab.paneContents.count, 3)
    XCTAssertEqual(
      tab.paneContents.first { $0.kind == .filePreview }?.filePreviewContext?.scroll.line, 9)
  }
}
