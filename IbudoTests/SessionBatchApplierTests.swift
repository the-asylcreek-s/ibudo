import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionBatchApplierTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 10)

  /// Two tabs with one terminal each. Every store built here has the same ids.
  /// Extra workspaces get one tab each, named after the workspace, so writer and viewer agree.
  private func makeStore(workspaces: [String] = []) -> WorkspaceStore {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/repo", now: start)
    store.selectedTabStore.createTab(select: false, now: start)
    for id in workspaces {
      store.createWorkspace(
        id: WorkspaceID(id), tabID: WorkspaceTabID("tab-\(id)"),
        paneID: PaneContentID("pane-\(id)"), now: start)
    }
    if !workspaces.isEmpty { store.selectWorkspace(WorkspaceStore.defaultWorkspaceID) }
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

  /// Every row that differs between two snapshots, plus a delete for every row that is gone.
  /// Window rows are left out.
  private func batch(from old: SessionRowSnapshot, to new: SessionRowSnapshot) -> SessionRowBatch {
    let stamp = Date.distantPast
    func changed<Row: Equatable>(_ new: [Row], _ old: [Row], _ stamped: (Row) -> Row) -> [Row] {
      new.filter { row in !old.contains { stamped($0) == stamped(row) } }
    }
    func gone<Row>(_ old: [Row], _ new: [Row], _ id: (Row) -> String, _ table: SessionTable)
      -> [SessionRowKey]
    {
      let kept = Set(new.map(id))
      return old.map(id).filter { !kept.contains($0) }.map { SessionRowKey(table: table, id: $0) }
    }
    return SessionRowBatch(
      sequence: 2, sessionRevision: "r2",
      workspaces: changed(new.workspaces, old.workspaces) { $0.withUpdatedAt(stamp) },
      workspaceTabs: changed(new.workspaceTabs, old.workspaceTabs) { $0.withUpdatedAt(stamp) },
      paneTabs: changed(new.paneTabs, old.paneTabs) { $0.withUpdatedAt(stamp) },
      layoutSnapshots: changed(new.layoutSnapshots, old.layoutSnapshots) {
        $0.withUpdatedAt(stamp)
      },
      deletes: gone(old.workspaces, new.workspaces, { $0.id }, .workspaces)
        + gone(old.workspaceTabs, new.workspaceTabs, { $0.id }, .workspaceTabs)
        + gone(old.paneTabs, new.paneTabs, { $0.id }, .paneTabs)
        + gone(old.layoutSnapshots, new.layoutSnapshots, { $0.workspaceTabID }, .layoutSnapshots))
  }

  /// The tab row at a new position, and in another workspace when `workspaceID` is given.
  private func repositioned(
    _ row: SessionWorkspaceTabRow, position: Int, in workspaceID: String? = nil
  ) throws -> SessionWorkspaceTabRow {
    var payload = row.payload
    if let workspaceID {
      var object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(row.payload.utf8)) as? [String: Any])
      object["workspaceID"] = workspaceID
      payload = String(
        decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
        as: UTF8.self)
    }
    return SessionWorkspaceTabRow(
      id: row.id, windowID: row.windowID, workspaceID: workspaceID ?? row.workspaceID,
      position: position, payload: payload, updatedAt: row.updatedAt + 1)
  }

  private func tabs(_ store: WorkspaceStore, in workspaceID: String) -> [WorkspaceTabRecord] {
    store.workspaces.first { $0.id.rawValue == workspaceID }?.tabStore.tabs ?? []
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

  /// base: two tabs; ws-a: its own tab plus one more.
  private func makeStoreWithTabsInWorkspace() -> WorkspaceStore {
    let store = makeStore(workspaces: ["ws-a"])
    store.workspaces[1].tabStore.createTab(select: false, now: start)
    return store
  }

  func testTabMovesBetweenWorkspaces() throws {
    let writer = makeStoreWithTabsInWorkspace()
    let old = try rows(of: writer, at: start)
    let movedID = writer.workspaces[0].tabStore.tabs[1].id
    let movedIndex = try XCTUnwrap(old.workspaceTabs.firstIndex { $0.id == movedID.rawValue })
    var new = old
    new.workspaceTabs[movedIndex] = try repositioned(
      old.workspaceTabs[movedIndex], position: 3, in: "ws-a")

    let viewer = makeStoreWithTabsInWorkspace()
    let untouchedBase = tabs(viewer, in: "base").filter { $0.id != movedID }
    let untouchedTarget = tabs(viewer, in: "ws-a")
    let applier = applier(for: viewer, mirroring: old)
    let result = try applied(applier.apply(batch(from: old, to: new)))

    XCTAssertEqual(tabs(viewer, in: "base"), untouchedBase)
    XCTAssertEqual(tabs(viewer, in: "ws-a").dropLast(), untouchedTarget[...])
    XCTAssertEqual(tabs(viewer, in: "ws-a").last?.id, movedID)
    XCTAssertEqual(Set(result.changedWorkspaces), ["base", "ws-a"])
    XCTAssertEqual(result.changedTabs, [movedID])
    XCTAssertTrue(result.removedTabs.isEmpty)
    XCTAssertTrue(result.panes.inserted.isEmpty)
    XCTAssertTrue(result.panes.removed.isEmpty)
  }

  func testDeletedSelectedTabMovesSelectionToNeighbour() throws {
    let writer = makeStore()
    let old = try rows(of: writer, at: start)
    let removedID = writer.selectedTabStore.tabs[1].id
    let removedPanes = writer.selectedTabStore.tabs[1].paneContents.map(\.id)
    writer.selectedTabStore.closeTab(removedID, now: start + 1)
    let new = try rows(of: writer, at: start + 1)

    let viewer = makeStore()
    viewer.selectedTabStore.selectTab(removedID)
    let keptID = viewer.selectedTabStore.tabs[0].id
    let result = try applied(
      applier(for: viewer, mirroring: old).apply(batch(from: old, to: new)))

    XCTAssertEqual(result.removedTabs, [removedID])
    XCTAssertEqual(result.changedWorkspaces, ["base"])
    XCTAssertEqual(result.panes.removed.map(\.content.id), removedPanes)
    XCTAssertFalse(removedPanes.isEmpty)
    XCTAssertEqual(viewer.selectedTabStore.tabs.map(\.id), [keptID])
    XCTAssertEqual(viewer.selectedTabStore.selectedTabID, keptID)
  }

  func testWorkspaceAddedAndRemovedInOneBatch() throws {
    let writer = makeStore(workspaces: ["ws-a", "ws-b"])
    let old = try rows(of: writer, at: start)
    let next = makeStore(workspaces: ["ws-b", "ws-c"])
    let new = try rows(of: next, at: start)

    let viewer = makeStore(workspaces: ["ws-a", "ws-b"])
    viewer.selectWorkspace("ws-a")
    let applier = applier(for: viewer, mirroring: old)
    let result = try applied(applier.apply(batch(from: old, to: new)))

    XCTAssertEqual(viewer.workspaces.map(\.id), ["base", "ws-b", "ws-c"])
    XCTAssertEqual(viewer.workspaces.map(\.id), next.workspaces.map(\.id))
    XCTAssertEqual(applier.mirror.orderedWorkspaceIDs(), ["base", "ws-b", "ws-c"])
    XCTAssertEqual(viewer.selectedWorkspaceID, "base")
    XCTAssertTrue(result.changedWorkspaces.contains("ws-a"))
    XCTAssertTrue(result.changedWorkspaces.contains("ws-c"))
    XCTAssertEqual(result.removedTabs, [WorkspaceTabID("tab-ws-a")])
  }

  func testBatchAddingTheBaseWorkspaceNeedsASnapshot() throws {
    let full = try rows(of: makeStore(), at: start)
    var seed = full
    seed.workspaces = []
    seed.workspaceTabs = []
    seed.paneTabs = []
    seed.layoutSnapshots = []

    let viewer = makeStore()
    let tabsBefore = viewer.workspaces.flatMap(\.tabStore.tabs)
    let applier = applier(for: viewer, mirroring: seed)
    let mirrorBefore = applier.mirror

    guard case .snapshotRequired(.baseWorkspaceAdded) = applier.apply(batch(from: seed, to: full))
    else { return XCTFail("a batch that adds the base workspace must ask for a snapshot") }
    XCTAssertEqual(viewer.workspaces.flatMap(\.tabStore.tabs), tabsBefore)
    XCTAssertEqual(applier.mirror, mirrorBefore)
  }

  func testReorderedTabsMatchWholeSessionRestore() throws {
    let writer = makeStore()
    let old = try rows(of: writer, at: start)
    let first = old.workspaceTabs[0]
    let second = old.workspaceTabs[1]
    var new = old
    new.workspaceTabs = [
      try repositioned(first, position: second.position),
      try repositioned(second, position: first.position),
    ]

    let planner = SessionRestorePlanner(
      defaultTerminalCWD: "/repo", usesReportedCWDForRelaunch: false)
    let restored = try planner.plan(from: new)
    let restoredIDs = try XCTUnwrap(restored.workspaces.first { $0.id == "base" }).tabs.map(\.id)

    let viewer = makeStore()
    let result = try applied(
      applier(for: viewer, mirroring: old).apply(batch(from: old, to: new)))

    XCTAssertEqual(restoredIDs.map(\.rawValue), [second.id, first.id])
    XCTAssertEqual(viewer.selectedTabStore.tabs.map(\.id), restoredIDs)
    XCTAssertEqual(result.changedWorkspaces, ["base"])
  }

  func testRefusedBatchesLeaveStoreAndMirrorUntouched() throws {
    let writer = makeStore()
    let old = try rows(of: writer, at: start)
    let brokenTab = old.workspaceTabs[0]
    let undecodable = SessionRowBatch(
      sequence: 2, sessionRevision: "r2",
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: brokenTab.id, windowID: brokenTab.windowID, workspaceID: brokenTab.workspaceID,
          position: brokenTab.position, payload: "{", updatedAt: start + 1)
      ])
    let cases: [(String, SessionRowBatch)] = [
      ("stale", SessionRowBatch(sequence: 1, sessionRevision: "r1")),
      ("gap", SessionRowBatch(sequence: 3, sessionRevision: "r3")),
      ("undecodable", undecodable),
    ]
    for (name, batch) in cases {
      let viewer = makeStore()
      let applier = applier(for: viewer, mirroring: old)
      let workspacesBefore = viewer.workspaces.map(\.id)
      let tabsBefore = viewer.workspaces.flatMap(\.tabStore.tabs)
      let mirrorBefore = applier.mirror

      switch (name, applier.apply(batch)) {
      case ("stale", .stale): break
      case ("gap", .snapshotRequired(.sequenceGap(expected: 2, got: 3))): break
      case ("undecodable", .snapshotRequired(.undecodableTab(let id))):
        XCTAssertEqual(id, brokenTab.id)
      case (_, let outcome): XCTFail("\(name): unexpected \(outcome)")
      }
      XCTAssertEqual(viewer.workspaces.map(\.id), workspacesBefore, name)
      XCTAssertEqual(viewer.workspaces.flatMap(\.tabStore.tabs), tabsBefore, name)
      XCTAssertEqual(applier.mirror, mirrorBefore, name)
      XCTAssertEqual(applier.mirror.sequence, 1, name)
    }
  }

  /// The batch installs tabs in id order, so the tab the pane left can come first or last.
  func testAPaneMovedToAnotherTabKeepsItsLiveState() throws {
    let location = try LocalFileLocation(path: "/repo/a.txt")
    func store(previewIn tabID: WorkspaceTabID, line: Int = 0) -> WorkspaceStore {
      let store = makeStore()
      store.selectedTabStore.createOrFocusLocalFilePreviewPane(
        context: FilePreviewPaneContext(
          location: location, scroll: FilePreviewScrollPosition(line: line)),
        in: tabID)
      return store
    }
    for (source, target): (WorkspaceTabID, WorkspaceTabID) in [
      ("tab-1", "tab-2"), ("tab-2", "tab-1"),
    ] {
      let old = try rows(of: store(previewIn: source), at: start)
      let new = try rows(of: store(previewIn: target), at: start + 1)
      let viewer = store(previewIn: source, line: 9)

      let result = try applied(
        applier(for: viewer, mirroring: old).apply(batch(from: old, to: new)))

      XCTAssertEqual(Set(result.changedTabs), [source, target])
      let moved = viewer.selectedTabStore.tabs.first { $0.id == target }?.paneContents.last
      XCTAssertEqual(moved?.filePreviewContext?.scroll.line, 9, "to \(target)")
    }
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
