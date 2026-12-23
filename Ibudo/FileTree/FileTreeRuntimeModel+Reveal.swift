import Foundation
import IbudoAppShell
import IbudoCore

extension FileTreeRuntimeStore {
  /// Call before waiting for the tree: the waits do not end in click order. The result says whether
  /// this is still the latest reveal.
  func claimReveal() -> @MainActor () -> Bool {
    let id = UUID()
    latestRevealID = id
    return { [weak self] in self?.latestRevealID == id }
  }
}

extension FileTreeRuntimeModel {
  /// Opens the folders down to `path`, selects it and asks the panel to scroll there. False when
  /// `path` is not under this tree's root. A tree with no root shows why itself.
  func reveal(_ path: String, isLatest: @MainActor () -> Bool = { true }) async -> Bool {
    guard let root = state.rootContext else { return true }
    guard
      let relativePath = try? FileTreePolicy.relativePath(
        rootPath: root.rootPath, absolutePath: path)
    else { return false }
    var isStale: Bool {
      !isLatest() || state.rootContext?.contextGeneration != root.contextGeneration
    }

    var directory = root.rootPath
    var deepest: FileTreeEntryID?
    for name in relativePath.split(separator: "/").map(String.init) {
      // A filtered entry is not in its listing at all, so the name decides before the lookup.
      if showEntries(named: name) {
        invalidateLoadedChildDirectoryStates()
        await revalidateRootAndExpandedDirectories()
        if isStale { return true }
      }
      var entry = listedEntry(name, in: directory)
      if entry == nil {
        // A root read replaces one in flight, which then skips the open folders: read those too.
        if directory == root.rootPath {
          await revalidateRootAndExpandedDirectories(rereadingRemoteUnavailable: true)
        } else {
          await refresh(path: directory)
        }
        if isStale { return true }
        entry = listedEntry(name, in: directory)
      }
      guard let entry else { break }
      deepest = entry.id
      guard FileTreePolicy.isContainerKind(entry.kind) else { break }
      if !state.expandedEntryIDs.contains(entry.id) { toggleExpansion(entry.id) }
      await loadOpenedDirectory(path: entry.absolutePath)
      if isStale { return true }
      directory = entry.absolutePath
    }

    if let deepest { select(deepest) }
    revealRequest = FileTreeRevealRequest(entryID: deepest)
    return true
  }

  /// Turns on the filters that would hide `name`. True when one changed.
  private func showEntries(named name: String) -> Bool {
    var changed = false
    if FileTreePolicy.isHiddenDotfile(name), !state.filters.showHiddenDotfiles {
      changed = toggleDotfiles()
    }
    if FileTreePolicy.isStaticNoiseName(name), !state.filters.showStaticNoise {
      changed = toggleStaticNoise()
    }
    return changed
  }

  private func listedEntry(_ name: String, in directory: String) -> FileTreeEntry? {
    guard case .loaded(let listing, _) = state.directoryStates[directory] else { return nil }
    return listing.entries.first { $0.name == name }
  }
}
