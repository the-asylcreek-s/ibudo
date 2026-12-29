import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

enum SessionBatchOutcome {
  case applied(SessionBatchResult)
  case stale
  case snapshotRequired(SessionSnapshotReason)
}

/// A batch applied to a copy of the mirror, before the store is touched.
enum SessionStagedBatch {
  case stale
  case snapshotRequired(SessionSnapshotReason)
  case ready(mirror: SessionRowMirror, delta: SessionRowDelta)
}

struct SessionBatchResult {
  /// Panes that entered or left the store; the caller prepares and releases their runtimes.
  var panes: SessionPaneDelta
  /// Tabs whose rows changed, including new ones and ones that moved to another workspace.
  var changedTabs: [WorkspaceTabID]
  /// Tabs that left the store entirely; a moved tab is in `changedTabs` instead.
  var removedTabs: [WorkspaceTabID]
  /// Added, renamed, removed, with reordered tabs, or that gained or lost a tab.
  var changedWorkspaces: [WorkspaceID]
  var warnings: [SessionRestoreWarning]
}

/// Applies one server batch to the store a tab at a time. The mirror and the store stay exactly
/// as they were unless the result is `.applied`. Selection, focus and every other device-local
/// value survive; only what the rows own changes.
///
/// Only a malformed payload or an undecodable tab row gives `.snapshotRequired`. Rows that are
/// valid JSON but do not restore cleanly (an unsupported pane kind, a terminal pane without
/// context, a layout that does not match the panes) are applied with a warning and a recovered
/// pane or layout, exactly as the whole-session restore does.
@MainActor
final class SessionBatchApplier {
  private struct SnapshotNeeded: Error {
    let reason: SessionSnapshotReason
  }

  private struct PlannedTabInstall {
    let workspaceID: WorkspaceID
    let planned: PlannedSessionTab
    let saved: SessionSavedValues
  }

  private struct Plan {
    var addedWorkspaces: [RestoredWorkspaceRecord] = []
    var tabInstalls: [PlannedTabInstall] = []
    var renames: [(id: WorkspaceID, name: String, updatedAt: Date)] = []
    var warnings: [SessionRestoreWarning] = []
  }

  private struct Staged {
    let baseSequence: UInt64?
    let batchSequence: UInt64
    let mirror: SessionRowMirror
    let delta: SessionRowDelta
  }

  private let workspaceStore: WorkspaceStore
  private let planner: SessionRestorePlanner
  /// The result of the last `stage`, kept so the `apply` that follows does not apply it again.
  private var staged: Staged?
  var mirror = SessionRowMirror() {
    didSet { staged = nil }
  }

  init(workspaceStore: WorkspaceStore, planner: SessionRestorePlanner) {
    self.workspaceStore = workspaceStore
    self.planner = planner
  }

  /// Applies the batch to a copy of the mirror and remembers the result for `apply`.
  func stage(_ batch: SessionRowBatch) -> SessionStagedBatch {
    var next = mirror
    switch next.apply(batch) {
    case .stale:
      return .stale
    case .snapshotRequired(let reason):
      return .snapshotRequired(reason)
    case .applied(let delta):
      staged = Staged(
        baseSequence: mirror.sequence, batchSequence: batch.sequence, mirror: next, delta: delta)
      return .ready(mirror: next, delta: delta)
    }
  }

  func apply(_ batch: SessionRowBatch) -> SessionBatchOutcome {
    var next: SessionRowMirror
    let delta: SessionRowDelta
    if let staged, staged.baseSequence == mirror.sequence, staged.batchSequence == batch.sequence {
      next = staged.mirror
      delta = staged.delta
    } else {
      next = mirror
      switch next.apply(batch) {
      case .stale:
        return .stale
      case .snapshotRequired(let reason):
        return .snapshotRequired(reason)
      case .applied(let applied):
        delta = applied
      }
    }
    staged = nil
    let plan: Plan
    do {
      plan = try makePlan(delta, rows: next)
    } catch {
      return .snapshotRequired(error.reason)
    }

    let panesBefore = workspaceStore.sessionPanes()
    install(plan, delta: delta, rows: next)
    let authoritative = Set(next.authoritativePaneIDs().map { PaneContentID($0) })
    mirror = next

    let changedWorkspaces =
      delta.workspacesAdded + delta.workspacesChanged
      + delta.workspacesRemoved + delta.workspacesWithTabOrderChange
      + delta.workspacesWithTabMembershipChange
    return .applied(
      SessionBatchResult(
        panes: .between(
          before: panesBefore, after: workspaceStore.sessionPanes(), authoritative: authoritative),
        changedTabs: delta.tabsChanged.map { WorkspaceTabID($0) },
        removedTabs: delta.tabsRemoved.map { WorkspaceTabID($0.tabID) },
        changedWorkspaces: changedWorkspaces.reduce(into: [WorkspaceID]()) { result, id in
          if !result.contains(WorkspaceID(id)) { result.append(WorkspaceID(id)) }
        },
        warnings: plan.warnings))
  }

  // Everything that can fail runs here, before the store is touched.
  private func makePlan(_ delta: SessionRowDelta, rows: SessionRowMirror) throws(SnapshotNeeded)
    -> Plan
  {
    // The store's own base workspace cannot be added to, only restored over.
    let addsBase = delta.workspacesAdded.contains {
      SessionRowMirror.normalized($0) == SessionRowMirror.baseID
    }
    guard !addsBase else { throw SnapshotNeeded(reason: .baseWorkspaceAdded) }
    var plan = Plan()
    var addedTabIDs = Set<String>()
    let workspaceOrder = rows.orderedWorkspaceIDs()
    for id in delta.workspacesAdded {
      let workspace = try decodeWorkspace(id, rows: rows)
      var tabs: [WorkspaceTabRecord] = []
      for (index, tabID) in rows.orderedTabIDs(in: id).enumerated() {
        let planned = try planTab(tabID, displayIndex: index + 1, rows: rows)
        plan.warnings += planned.warnings
        tabs.append(planned.record)
        addedTabIDs.insert(tabID)
      }
      guard let first = tabs.first else { throw SnapshotNeeded(reason: .emptyWorkspace(id)) }
      plan.addedWorkspaces.append(
        RestoredWorkspaceRecord(
          id: WorkspaceID(id), displayIndex: (workspaceOrder.firstIndex(of: id) ?? 0) + 1,
          name: workspace.payload.name, isDefault: false, selectedTabID: first.id, tabs: tabs,
          createdAt: workspace.payload.createdAt, updatedAt: workspace.payload.updatedAt))
    }
    for tabID in delta.tabsChanged where !addedTabIDs.contains(tabID) {
      guard let tabRows = rows.tabRows(tabID) else { continue }
      let workspaceID = SessionRowMirror.normalized(tabRows.tab.workspaceID)
      let index = rows.orderedTabIDs(in: workspaceID).firstIndex(of: tabID) ?? 0
      let planned = try planTab(tabID, displayIndex: index + 1, rows: rows)
      plan.warnings += planned.warnings
      plan.tabInstalls.append(
        PlannedTabInstall(
          workspaceID: WorkspaceID(workspaceID), planned: planned,
          saved: savedValues(for: tabID, before: delta.before)))
    }
    for id in delta.workspacesChanged where !delta.workspacesAdded.contains(id) {
      let workspace = try decodeWorkspace(id, rows: rows)
      plan.renames.append((WorkspaceID(id), workspace.payload.name, workspace.payload.updatedAt))
    }
    return plan
  }

  private func install(_ plan: Plan, delta: SessionRowDelta, rows: SessionRowMirror) {
    // A tab that changed workspace is installed in the new one first, then dropped from the old.
    var movedFrom: [(owner: WorkspaceRecord, tabID: WorkspaceTabID)] = []
    func noteOwner(of tabID: WorkspaceTabID, excluding workspaceID: WorkspaceID) {
      if let owner = workspaceStore.workspaces.first(where: { workspace in
        workspace.id != workspaceID && workspace.tabStore.tabs.contains { $0.id == tabID }
      }) {
        movedFrom.append((owner, tabID))
      }
    }

    for id in delta.workspacesRemoved { workspaceStore.removeSessionWorkspace(WorkspaceID(id)) }
    for record in plan.addedWorkspaces {
      for tab in record.tabs { noteOwner(of: tab.id, excluding: record.id) }
      workspaceStore.addSessionWorkspace(record)
    }
    // Read before any install: either tab of a moved pane can come first.
    let tabsBefore = workspaceStore.workspaces.flatMap(\.tabStore.tabs)
    for entry in plan.tabInstalls {
      let tabID = entry.planned.record.id
      noteOwner(of: tabID, excluding: entry.workspaceID)
      workspaceStore.workspaces.first { $0.id == entry.workspaceID }?.tabStore
        .installSessionTab(
          entry.planned.record, saved: entry.saved,
          panesElsewhere: tabsBefore.filter { $0.id != tabID }.flatMap(\.paneContents))
    }
    let removedWorkspaces = Set(delta.workspacesRemoved)
    for removed in delta.tabsRemoved where !removedWorkspaces.contains(removed.workspaceID) {
      workspaceStore.workspaces.first { $0.id.rawValue == removed.workspaceID }?.tabStore
        .removeSessionTab(WorkspaceTabID(removed.tabID))
    }
    for moved in movedFrom { moved.owner.tabStore.removeSessionTab(moved.tabID) }
    for rename in plan.renames {
      workspaceStore.renameSessionWorkspace(
        rename.id, name: rename.name, updatedAt: rename.updatedAt)
    }

    for workspace in workspaceStore.workspaces {
      let expected = rows.orderedTabIDs(in: workspace.id.rawValue).map { WorkspaceTabID($0) }
      if !expected.isEmpty, workspace.tabStore.tabs.map(\.id) != expected {
        workspace.tabStore.orderSessionTabs(expected)
      }
    }
    let expectedWorkspaces = rows.orderedWorkspaceIDs().map { WorkspaceID($0) }
    if workspaceStore.workspaces.map(\.id) != expectedWorkspaces {
      workspaceStore.orderSessionWorkspaces(expectedWorkspaces)
    }
  }

  private func planTab(_ tabID: String, displayIndex: Int, rows: SessionRowMirror)
    throws(SnapshotNeeded) -> PlannedSessionTab
  {
    guard let tabRows = rows.tabRows(tabID) else {
      throw SnapshotNeeded(reason: .undecodableTab(tabID))
    }
    do {
      if let planned = try planner.planTab(tabRows, displayIndex: displayIndex) { return planned }
    } catch {}
    throw SnapshotNeeded(reason: .undecodableTab(tabID))
  }

  private func decodeWorkspace(_ id: String, rows: SessionRowMirror) throws(SnapshotNeeded)
    -> DecodedSessionWorkspace
  {
    guard let row = rows.workspaceRow(id),
      let workspace = planner.rowDecoder.decodeRows(
        SessionRowSnapshot(
          windows: [], workspaces: [row], workspaceTabs: [], paneTabs: [], layoutSnapshots: [],
          updatedAt: row.updatedAt)
      ).workspaces.first
    else { throw SnapshotNeeded(reason: .undecodableWorkspace(id)) }
    return workspace
  }

  private func savedValues(for tabID: String, before: SessionRowMirror) -> SessionSavedValues {
    guard let snapshot = before.tabRows(tabID)?.snapshot else { return SessionSavedValues() }
    return SessionSavedValues(
      terminalDirectories: SessionViewStateRows.terminalDirectories(in: snapshot),
      tabTitle: SessionViewStateRows.workspaceTabTitles(in: snapshot)[WorkspaceTabID(tabID)])
  }
}
