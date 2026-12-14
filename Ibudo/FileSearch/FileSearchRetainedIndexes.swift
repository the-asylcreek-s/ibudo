import IbudoCore

struct FileSearchRetainedSnapshot: Equatable, Sendable {
  let root: FileSearchRootIdentity
  let status: FileSearchIndexStatus
  let records: [FileSearchRecord]
}

/// The last completed index of each tab, kept in memory so a tab you switch back to shows it
/// at once. Nothing is persisted: after a relaunch the Go owner rebuilds the index.
@MainActor
final class FileSearchRetainedIndexes {
  private var snapshots: [WorkspaceTabID: FileSearchRetainedSnapshot] = [:]

  func retain(root: FileSearchRootIdentity, status: FileSearchIndexStatus, records: [FileSearchRecord]) {
    switch status {
    case .ready, .limited:
      snapshots[root.workspaceTabID] = FileSearchRetainedSnapshot(
        root: root, status: status, records: records)
    default:
      return
    }
  }

  func markStale(root: FileSearchRootIdentity) {
    guard let snapshot = snapshots[root.workspaceTabID], hasSameScope(snapshot.root, root),
      let summary = completedSummary(snapshot.status)
    else {
      return
    }
    snapshots[root.workspaceTabID] = FileSearchRetainedSnapshot(
      root: snapshot.root, status: .stale(summary), records: snapshot.records)
  }

  /// A snapshot of an earlier root generation may be out of date, so it comes back `.stale`.
  func snapshot(for rootContext: FileTreeRootContext) -> FileSearchRetainedSnapshot? {
    guard let snapshot = snapshots[rootContext.workspaceTabID],
      snapshot.root.workspaceID == rootContext.workspaceID,
      snapshot.root.rootPath == rootContext.rootPath,
      snapshot.root.sourcePaneContentID == rootContext.sourcePaneContentID
    else {
      return nil
    }
    if snapshot.root.rootGeneration == rootContext.contextGeneration {
      return snapshot
    }
    guard let summary = completedSummary(snapshot.status),
      let root = try? FileSearchRootIdentity(
        workspaceID: snapshot.root.workspaceID,
        workspaceTabID: snapshot.root.workspaceTabID,
        rootPath: snapshot.root.rootPath,
        sourcePaneContentID: snapshot.root.sourcePaneContentID,
        rootGeneration: rootContext.contextGeneration,
        indexGeneration: snapshot.root.indexGeneration,
        contentRevision: snapshot.root.contentRevision
      )
    else {
      return nil
    }
    return FileSearchRetainedSnapshot(root: root, status: .stale(summary), records: snapshot.records)
  }

  func remove(tabID: WorkspaceTabID) {
    snapshots[tabID] = nil
  }

  func removeAll() {
    snapshots = [:]
  }

  func prune(liveTabIDs: Set<WorkspaceTabID>) {
    snapshots = snapshots.filter { liveTabIDs.contains($0.key) }
  }

  private func hasSameScope(_ lhs: FileSearchRootIdentity, _ rhs: FileSearchRootIdentity) -> Bool {
    lhs.workspaceID == rhs.workspaceID && lhs.rootPath == rhs.rootPath
      && lhs.sourcePaneContentID == rhs.sourcePaneContentID
  }

  private func completedSummary(_ status: FileSearchIndexStatus) -> FileSearchIndexSummary? {
    switch status {
    case .ready(let summary), .limited(let summary), .stale(let summary):
      return summary
    default:
      return nil
    }
  }
}
