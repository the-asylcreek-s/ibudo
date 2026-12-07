import Foundation
import Testing

@testable import IbudoStorage

@Suite("SessionRowMirror")
struct SessionRowMirrorSwiftPMTests {
  private let stamp = Date(timeIntervalSince1970: 1)

  private func workspace(_ id: String, position: Int = 1, name: String = "") -> SessionWorkspaceRow
  {
    SessionWorkspaceRow(
      id: id, windowID: "w", position: position, payload: "ws-\(id)-\(name)", updatedAt: stamp)
  }

  private func tab(
    _ id: String, in workspaceID: String = "base", position: Int = 1, payload: String = ""
  ) -> SessionWorkspaceTabRow {
    SessionWorkspaceTabRow(
      id: id, windowID: "w", workspaceID: workspaceID, position: position,
      payload: payload.isEmpty ? "tab-\(id)" : payload, updatedAt: stamp)
  }

  private func pane(_ id: String, in tabID: String, position: Int = 1) -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id, workspaceTabID: tabID, position: position, kind: "terminal", payload: "pane-\(id)",
      updatedAt: stamp)
  }

  private func layout(_ tabID: String, payload: String = "") -> SessionLayoutSnapshotRow {
    SessionLayoutSnapshotRow(
      workspaceTabID: tabID, layoutVersion: 1,
      payload: payload.isEmpty ? "layout-\(tabID)" : payload, updatedAt: stamp)
  }

  /// base: t1 (p1), t2 (p2); w2: t3 (p3).
  private func mirror(
    sequence: UInt64 = 10, extraTabs: [SessionWorkspaceTabRow] = [],
    extraPanes: [SessionPaneTabRow] = []
  ) -> SessionRowMirror {
    SessionRowMirror(
      snapshot: SessionRowSnapshot(
        windows: [SessionWindowRow(id: "w", payload: "win", updatedAt: stamp)],
        workspaces: [workspace("base"), workspace("w2", position: 2)],
        workspaceTabs: [tab("t1"), tab("t2", position: 2), tab("t3", in: "w2")] + extraTabs,
        paneTabs: [pane("p1", in: "t1"), pane("p2", in: "t2"), pane("p3", in: "t3")] + extraPanes,
        layoutSnapshots: [layout("t1"), layout("t2"), layout("t3")], updatedAt: stamp),
      sequence: sequence, sessionRevision: "rev-\(sequence)")
  }

  private func batch(
    _ sequence: UInt64 = 11, workspaces: [SessionWorkspaceRow] = [],
    tabs: [SessionWorkspaceTabRow] = [], panes: [SessionPaneTabRow] = [],
    layouts: [SessionLayoutSnapshotRow] = [], deletes: [SessionRowKey] = []
  ) -> SessionRowBatch {
    SessionRowBatch(
      sequence: sequence, sessionRevision: "rev-\(sequence)", workspaces: workspaces,
      workspaceTabs: tabs, paneTabs: panes, layoutSnapshots: layouts, deletes: deletes)
  }

  private func applied(_ outcome: SessionRowApplyOutcome) throws -> SessionRowDelta {
    guard case .applied(let delta) = outcome else {
      throw Failure(description: "expected applied, got \(outcome)")
    }
    return delta
  }

  private struct Failure: Error, CustomStringConvertible { var description: String }

  @Test func snapshotHoldsTheSeedAfterABatchThatChangesNothing() throws {
    var mirror = mirror()
    let seed = mirror.snapshot
    _ = try applied(mirror.apply(batch()))
    #expect(mirror.snapshot == seed)
    #expect(SessionRowMirror(snapshot: seed, sequence: 10, sessionRevision: "rev-10").snapshot == seed)
  }

  @Test func snapshotFollowsUpsertsAndOmitsDeletedRows() throws {
    var mirror = mirror()
    _ = try applied(
      mirror.apply(
        batch(
          panes: [pane("p4", in: "t1", position: 2)],
          deletes: [SessionRowKey(table: .workspaceTabs, id: "t2")])))
    let rows = mirror.snapshot
    #expect(rows.workspaceTabs.map(\.id) == ["t1", "t3"])
    #expect(rows.paneTabs.map(\.id) == ["p1", "p3", "p4"])
    #expect(rows.layoutSnapshots.map(\.workspaceTabID) == ["t1", "t3"])
  }

  @Test
  func paneRowBatchMarksOnlyThatTabChanged() throws {
    var mirror = mirror()
    let delta = try applied(mirror.apply(batch(panes: [pane("p1b", in: "t1", position: 2)])))

    #expect(delta.tabsChanged == ["t1"])
    #expect(delta.tabsRemoved.isEmpty)
    #expect(delta.workspacesWithTabOrderChange.isEmpty)
    #expect(!delta.workspaceOrderChanged)
    #expect(delta.before.tabRows("t1")?.panes.map(\.id) == ["p1"])
    #expect(mirror.tabRows("t1")?.panes.map(\.id) == ["p1", "p1b"])
    #expect(mirror.sequence == 11)
    #expect(mirror.sessionRevision == "rev-11")
  }

  @Test
  func positionOnlyTabUpsertIsReorderNotContentChange() throws {
    var mirror = mirror()
    let delta = try applied(
      mirror.apply(batch(tabs: [tab("t1", position: 2), tab("t2", position: 1)])))

    #expect(delta.tabsChanged.isEmpty)
    #expect(delta.workspacesWithTabOrderChange == ["base"])
    #expect(mirror.orderedTabIDs(in: "base") == ["t2", "t1"])
  }

  @Test
  func workspaceDeleteCascadesChildren() throws {
    var cascaded = mirror()
    let delta = try applied(
      cascaded.apply(batch(deletes: [SessionRowKey(table: .workspaces, id: "w2")])))
    #expect(delta.workspacesRemoved == ["w2"])
    #expect(delta.tabsRemoved == [RemovedTab(tabID: "t3", workspaceID: "w2")])
    #expect(cascaded.tabRows("t3") == nil)
    #expect(cascaded.orderedWorkspaceIDs() == ["base"])

    // Deletes run first, so the upserts of the same batch rebuild the workspace.
    var rebuilt = mirror()
    let rebuiltDelta = try applied(
      rebuilt.apply(
        batch(
          workspaces: [workspace("w2", position: 2, name: "again")],
          tabs: [tab("t4", in: "w2")], panes: [pane("p4", in: "t4")],
          deletes: [SessionRowKey(table: .workspaces, id: "w2")])))
    #expect(rebuiltDelta.tabsRemoved == [RemovedTab(tabID: "t3", workspaceID: "w2")])
    #expect(rebuiltDelta.tabsChanged == ["t4"])
    #expect(rebuilt.orderedTabIDs(in: "w2") == ["t4"])
    #expect(rebuilt.tabRows("t4")?.panes.map(\.id) == ["p4"])
  }

  @Test
  func paneUpsertedUnderAnotherTabMarksBothTabsChanged() throws {
    var mirror = mirror()
    let delta = try applied(mirror.apply(batch(panes: [pane("p1", in: "t2")])))

    #expect(delta.tabsChanged == ["t1", "t2"])
    #expect(mirror.tabRows("t1")?.panes.isEmpty == true)
    #expect(mirror.tabRows("t2")?.panes.map(\.id) == ["p1", "p2"])
  }

  @Test
  func tabMovingBetweenWorkspacesChangesMembershipOfBoth() throws {
    // w2 keeps t3, so the move does not empty it.
    var mirror = SessionRowMirror(
      snapshot: SessionRowSnapshot(
        windows: [], workspaces: [workspace("base"), workspace("w2", position: 2)],
        workspaceTabs: [
          tab("t1"), tab("t2", position: 2), tab("t3", in: "w2"), tab("t4", in: "w2", position: 2),
        ],
        paneTabs: [], layoutSnapshots: [], updatedAt: stamp),
      sequence: 10, sessionRevision: "rev-10")
    let delta = try applied(mirror.apply(batch(tabs: [tab("t4", in: "base", position: 3)])))

    #expect(delta.workspacesWithTabMembershipChange == ["base", "w2"])
    #expect(delta.workspacesWithTabOrderChange.isEmpty)
    #expect(delta.tabsRemoved.isEmpty)
  }

  @Test
  func rowsThatWereAlreadyInconsistentDoNotFailLaterBatches() throws {
    let orphan = pane("orphan", in: "gone")
    var mirror = mirror(extraPanes: [orphan])
    let delta = try applied(mirror.apply(batch(panes: [pane("p1b", in: "t1", position: 2)])))
    #expect(delta.tabsChanged == ["t1"])

    // A batch that creates a new orphan is still refused, with the lowest new key.
    let untouched = mirror
    #expect(
      mirror.apply(batch(12, panes: [pane("zz", in: "gone2"), pane("aa", in: "gone3")]))
        == .snapshotRequired(.danglingRow(SessionRowKey(table: .paneTabs, id: "aa"))))
    #expect(mirror == untouched)
  }

  @Test
  func tabWithoutItsWorkspaceIsNotReportedAsChanged() throws {
    var mirror = mirror(extraTabs: [tab("lost", in: "gone")])
    let delta = try applied(mirror.apply(batch(panes: [pane("p1b", in: "t1", position: 2)])))
    #expect(delta.tabsChanged == ["t1"])
  }

  @Test
  func inconsistentBatchesRequireSnapshot() {
    let cases: [(String, SessionRowBatch, SessionSnapshotReason)] = [
      (
        "dangling pane", batch(panes: [pane("px", in: "missing")]),
        .danglingRow(SessionRowKey(table: .paneTabs, id: "px"))
      ),
      (
        "dangling layout", batch(layouts: [layout("missing")]),
        .danglingRow(SessionRowKey(table: .layoutSnapshots, id: "missing"))
      ),
      (
        "tab under deleted workspace",
        batch(
          tabs: [tab("t9", in: "w2")], deletes: [SessionRowKey(table: .workspaces, id: "w2")]),
        .danglingRow(SessionRowKey(table: .workspaceTabs, id: "t9"))
      ),
      (
        "last tab removed", batch(deletes: [SessionRowKey(table: .workspaceTabs, id: "t3")]),
        .emptyWorkspace("w2")
      ),
      ("sequence gap", batch(12), .sequenceGap(expected: 11, got: 12)),
      (
        "base removed", batch(deletes: [SessionRowKey(table: .workspaces, id: "base")]),
        .baseWorkspaceMissing
      ),
    ]
    for (name, badBatch, reason) in cases {
      var mirror = mirror()
      let untouched = mirror
      #expect(mirror.apply(badBatch) == .snapshotRequired(reason), "\(name)")
      #expect(mirror == untouched, "\(name) left the mirror changed")
    }

    var mirror = mirror()
    let untouched = mirror
    #expect(mirror.apply(batch(10, panes: [pane("p9", in: "t1")])) == .stale)
    #expect(mirror.apply(batch(3, panes: [pane("p9", in: "t1")])) == .stale)
    #expect(mirror == untouched)
  }
}
