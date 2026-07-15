import Foundation
import IbudoCore
import IbudoServices

struct FileTreePresentationRetention {
  private struct RootSnapshot {
    var directoryListings: [String: FileTreeDirectoryListing]
    var expandedEntryIDs: Set<FileTreeEntryID>
    var selectedEntryID: FileTreeEntryID?
    var filters: FileTreeFilters
    var refreshFailures: [String: FileTreeRefreshFailureReason]
  }

  private var rootSnapshots: [String: RootSnapshot] = [:]
  private var rootSnapshotAccessOrder: [String] = []

  func hasSnapshot(for rootPath: String) -> Bool {
    rootSnapshots[rootPath] != nil
  }

  func isExpandedDirectoryPath(
    _ path: String,
    rootPath: String?,
    expandedEntryIDs: Set<FileTreeEntryID>
  ) -> Bool {
    guard
      let rootPath,
      let relativePath = try? FileTreePolicy.relativePath(
        rootPath: rootPath,
        absolutePath: path
      ),
      !relativePath.isEmpty
    else {
      return false
    }
    var ancestorPath = ""
    for component in relativePath.split(separator: "/") {
      ancestorPath = ancestorPath.isEmpty ? String(component) : ancestorPath + "/" + component
      guard expandedEntryIDs.contains(FileTreeEntryID(ancestorPath)) else {
        return false
      }
    }
    return true
  }

  mutating func retain(state: FileTreePanelState, rootContext: FileTreeRootContext) {
    var directoryListings: [String: FileTreeDirectoryListing] = [:]
    for (directoryPath, directoryState) in state.directoryStates
    where isPresentationVisibleDirectoryPath(
      directoryPath,
      rootPath: rootContext.rootPath,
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
    rootSnapshots[rootContext.rootPath] = RootSnapshot(
      directoryListings: directoryListings,
      expandedEntryIDs: state.expandedEntryIDs,
      selectedEntryID: state.selectedEntryID,
      filters: state.filters,
      refreshFailures: state.refreshFailures.filter { directoryListings[$0.key] != nil }
    )
    touchRootSnapshot(rootContext.rootPath)
    evictInactiveSnapshots(activeRootPath: rootContext.rootPath)
  }

  mutating func reconcile(
    rootPath: String,
    rootContext: FileTreeRootContext
  ) -> FileTreePresentationReconciliation? {
    guard let snapshot = rootSnapshots[rootPath] else {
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
          requestID: FileTreeRequestID(UUID().uuidString)
        )
      else {
        continue
      }
      directoryStates[directoryPath] = .loaded(listing, identity)
    }
    touchRootSnapshot(rootPath)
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

  mutating func evictInactiveSnapshots(activeRootPath: String?) {
    while rootSnapshots.count > 8 {
      guard
        let evictionIndex = rootSnapshotAccessOrder.firstIndex(where: {
          $0 != activeRootPath && rootSnapshots[$0] != nil
        })
      else {
        return
      }
      let evictedRootPath = rootSnapshotAccessOrder.remove(at: evictionIndex)
      rootSnapshots[evictedRootPath] = nil
    }
  }

  mutating func removeAll() {
    rootSnapshots = [:]
    rootSnapshotAccessOrder = []
  }

  private func isPresentationVisibleDirectoryPath(
    _ directoryPath: String,
    rootPath: String,
    expandedEntryIDs: Set<FileTreeEntryID>
  ) -> Bool {
    directoryPath == rootPath
      || isExpandedDirectoryPath(
        directoryPath,
        rootPath: rootPath,
        expandedEntryIDs: expandedEntryIDs
      )
  }

  private mutating func touchRootSnapshot(_ rootPath: String) {
    rootSnapshotAccessOrder.removeAll { $0 == rootPath }
    rootSnapshotAccessOrder.append(rootPath)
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
