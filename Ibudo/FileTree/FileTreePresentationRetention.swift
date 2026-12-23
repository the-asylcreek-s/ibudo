import Foundation
import IbudoCore
import IbudoServices

/// The helper session and connection generation are left out on purpose: a new SSH session to the
/// same host in the same pane keeps its open folders and reads them again.
struct FileTreeSnapshotKey: Hashable {
  let rootPath: String
  /// Nil for a local folder, which is one tree whichever pane shows it.
  private let sourcePaneContentID: PaneContentID?
  private let launchIdentity: SSHPaneLaunchIdentity?

  init?(_ target: FileTreeRuntimeTarget) {
    guard let rootPath = try? FileTreePolicy.validateLocalAbsolutePath(target.rootPath)
    else { return nil }
    self.rootPath = rootPath
    let isRemote = target.remoteContext != nil
    sourcePaneContentID = isRemote ? target.sourcePaneContentID : nil
    launchIdentity = isRemote ? target.launchIdentity : nil
  }

  // `SSHPaneLaunchIdentity` is not Hashable; equality still compares it.
  func hash(into hasher: inout Hasher) {
    hasher.combine(rootPath)
    hasher.combine(sourcePaneContentID)
  }
}

extension FileTreeRootContext {
  /// Traces leave remote paths out by the `remote-` prefix.
  func makeRequestID() -> FileTreeRequestID {
    FileTreeRequestID((isRemote ? "remote-" : "") + UUID().uuidString)
  }
}

@MainActor
final class FileTreePresentationRetention {
  private struct RootSnapshot {
    var directoryListings: [String: FileTreeDirectoryListing]
    var expandedEntryIDs: Set<FileTreeEntryID>
    var selectedEntryID: FileTreeEntryID?
    var filters: FileTreeFilters
    var refreshFailures: [String: FileTreeRefreshFailureReason]
  }

  private var rootSnapshots: [FileTreeSnapshotKey: RootSnapshot] = [:]
  private var rootSnapshotAccessOrder: [FileTreeSnapshotKey] = []

  func hasSnapshot(for key: FileTreeSnapshotKey) -> Bool {
    rootSnapshots[key] != nil
  }

  func invalidateListings(where isInvalidated: (String) -> Bool) {
    for (key, snapshot) in rootSnapshots {
      for directoryPath in snapshot.directoryListings.keys where isInvalidated(directoryPath) {
        rootSnapshots[key]?.directoryListings[directoryPath] = nil
        rootSnapshots[key]?.refreshFailures[directoryPath] = nil
      }
    }
  }

  func retain(state: FileTreePanelState, for key: FileTreeSnapshotKey) {
    var directoryListings: [String: FileTreeDirectoryListing] = [:]
    for (directoryPath, directoryState) in state.directoryStates
    where isPresentationVisibleDirectoryPath(
      directoryPath,
      rootPath: key.rootPath,
      expandedEntryIDs: state.expandedEntryIDs
    ) {
      guard case .loaded(let listing, _) = directoryState else {
        continue
      }
      directoryListings[directoryPath] = listing
    }
    guard !directoryListings.isEmpty else {
      return
    }
    rootSnapshots[key] = RootSnapshot(
      directoryListings: directoryListings,
      expandedEntryIDs: state.expandedEntryIDs,
      selectedEntryID: state.selectedEntryID,
      filters: state.filters,
      refreshFailures: state.refreshFailures.filter { directoryListings[$0.key] != nil }
    )
    touchRootSnapshot(key)
    evictInactiveSnapshots(activeKey: key)
  }

  func reconcile(
    key: FileTreeSnapshotKey,
    rootContext: FileTreeRootContext
  ) -> FileTreePresentationReconciliation? {
    guard let snapshot = rootSnapshots[key] else {
      return nil
    }
    var directoryStates: [String: FileTreeDirectoryState] = [:]
    for (directoryPath, listing) in snapshot.directoryListings {
      guard
        let identity = try? FileTreeRequestIdentity(
          workspaceID: rootContext.workspaceID,
          workspaceTabID: rootContext.workspaceTabID,
          panelMode: .files,
          rootPath: rootContext.rootPath,
          directoryPath: directoryPath,
          sourcePaneContentID: rootContext.sourcePaneContentID,
          contextGeneration: rootContext.contextGeneration,
          requestID: rootContext.makeRequestID()
        )
      else {
        continue
      }
      directoryStates[directoryPath] = .loaded(listing, identity)
    }
    touchRootSnapshot(key)
    return FileTreePresentationReconciliation(
      directoryStates: directoryStates,
      expandedEntryIDs: snapshot.expandedEntryIDs,
      selectedEntryID: snapshot.selectedEntryID,
      filters: snapshot.filters,
      refreshFailures: snapshot.refreshFailures
    )
  }

  func reconcileSelection(
    expandedEntryIDs: Set<FileTreeEntryID>,
    selectedEntryID: FileTreeEntryID?,
    refreshedDirectoryPath: String,
    rootPath: String,
    visibleEntryIDs: Set<FileTreeEntryID>
  ) -> FileTreeSelectionReconciliation {
    let retainedEntryIDs = retainedEntryIDs(
      afterRefreshing: refreshedDirectoryPath,
      rootPath: rootPath,
      visibleEntryIDs: visibleEntryIDs
    )
    let retainedSelection: FileTreeEntryID?
    if let selectedEntryID, !retainedEntryIDs(selectedEntryID) {
      retainedSelection = nearestRetainedAncestorEntryID(
        for: selectedEntryID,
        rootPath: rootPath,
        refreshedDirectoryPath: refreshedDirectoryPath,
        retainedEntryIDs: retainedEntryIDs
      )
    } else {
      retainedSelection = selectedEntryID
    }
    return FileTreeSelectionReconciliation(
      expandedEntryIDs: expandedEntryIDs.filter { retainedEntryIDs($0) },
      selectedEntryID: retainedSelection
    )
  }

  func evictInactiveSnapshots(activeKey: FileTreeSnapshotKey?) {
    while rootSnapshots.count > 8 {
      guard
        let evictionIndex = rootSnapshotAccessOrder.firstIndex(where: {
          $0 != activeKey && rootSnapshots[$0] != nil
        })
      else {
        return
      }
      let evictedKey = rootSnapshotAccessOrder.remove(at: evictionIndex)
      rootSnapshots[evictedKey] = nil
    }
  }

  private func isPresentationVisibleDirectoryPath(
    _ directoryPath: String,
    rootPath: String,
    expandedEntryIDs: Set<FileTreeEntryID>
  ) -> Bool {
    directoryPath == rootPath
      || FileTreePolicy.isExpandedDirectoryPath(
        directoryPath,
        rootPath: rootPath,
        expandedEntryIDs: expandedEntryIDs
      )
  }

  private func touchRootSnapshot(_ key: FileTreeSnapshotKey) {
    rootSnapshotAccessOrder.removeAll { $0 == key }
    rootSnapshotAccessOrder.append(key)
  }

  private func nearestRetainedAncestorEntryID(
    for entryID: FileTreeEntryID,
    rootPath: String,
    refreshedDirectoryPath: String,
    retainedEntryIDs: (FileTreeEntryID) -> Bool
  ) -> FileTreeEntryID? {
    let refreshedRelativePath =
      (try? FileTreePolicy.relativePath(
        rootPath: rootPath,
        absolutePath: refreshedDirectoryPath
      )) ?? ""
    var ancestorPath = parentRelativePath(of: entryID.rawValue)

    while let path = ancestorPath {
      guard !path.isEmpty else {
        return nil
      }
      let ancestorID = FileTreeEntryID(path)
      if path == refreshedRelativePath || retainedEntryIDs(ancestorID) {
        return ancestorID
      }
      ancestorPath = parentRelativePath(of: path)
    }

    return nil
  }

  private func retainedEntryIDs(
    afterRefreshing directoryPath: String,
    rootPath: String,
    visibleEntryIDs: Set<FileTreeEntryID>
  ) -> (FileTreeEntryID) -> Bool {
    let directoryRelativePath =
      (try? FileTreePolicy.relativePath(
        rootPath: rootPath,
        absolutePath: directoryPath
      )) ?? ""
    let visibleChildPrefixes = Set(
      visibleEntryIDs.compactMap {
        childPrefix($0, in: directoryRelativePath)
      })

    return { entryID in
      guard self.isInside(entryID, directoryRelativePath: directoryRelativePath) else {
        return true
      }
      guard let childPrefix = self.childPrefix(entryID, in: directoryRelativePath) else {
        return true
      }
      return visibleChildPrefixes.contains(childPrefix)
    }
  }

  private func isInside(
    _ entryID: FileTreeEntryID,
    directoryRelativePath: String
  ) -> Bool {
    directoryRelativePath.isEmpty || entryID.rawValue.hasPrefix(directoryRelativePath + "/")
  }

  private func childPrefix(
    _ entryID: FileTreeEntryID,
    in directoryRelativePath: String
  ) -> String? {
    let relativePath = entryID.rawValue
    guard directoryRelativePath.isEmpty else {
      let prefix = directoryRelativePath + "/"
      guard relativePath.hasPrefix(prefix) else {
        return nil
      }
      let childRemainder = relativePath.dropFirst(prefix.count)
      guard let firstComponent = childRemainder.split(separator: "/").first else {
        return nil
      }
      return prefix + firstComponent
    }
    return relativePath.split(separator: "/").first.map(String.init)
  }

  private func parentRelativePath(of relativePath: String) -> String? {
    guard !relativePath.isEmpty else {
      return nil
    }
    let components = relativePath.split(separator: "/")
    guard components.count > 1 else {
      return ""
    }
    return components.dropLast().joined(separator: "/")
  }
}

struct FileTreePresentationReconciliation {
  var directoryStates: [String: FileTreeDirectoryState]
  var expandedEntryIDs: Set<FileTreeEntryID>
  var selectedEntryID: FileTreeEntryID?
  var filters: FileTreeFilters
  var refreshFailures: [String: FileTreeRefreshFailureReason]
}

struct FileTreeSelectionReconciliation {
  var expandedEntryIDs: Set<FileTreeEntryID>
  var selectedEntryID: FileTreeEntryID?
}
