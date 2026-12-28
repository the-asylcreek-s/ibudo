import IbudoAppShell
import IbudoCommands
import IbudoCore

extension FileTreePanelPresentation {
  /// Offers the nvim of the terminal the tree follows. A focused preview or diff has none,
  /// and a tree never borrows the nvim of another pane.
  mutating func offerNvimOpen(
    _ payload: [String: ActionPayload]?, context: ActionContextSnapshot
  ) {
    guard let root = state.rootContext, let selected = context.selectedPane,
      selected.kind.isTerminalLike, selected.id == root.actingPaneContentID
    else { return }
    nvimOpenPayload = payload
  }
}

func makeFileTreePanelPresentation(
  treeState: FileTreePanelState,
  searchSnapshot: FileTreePanelSearchSnapshot?,
  searchWorkIdentities: Set<FileSearchPresentationWorkIdentity>
) -> FileTreePanelPresentation {
  let rootContext = treeState.rootContext
  let compatibleSearchSnapshot: FileTreePanelSearchSnapshot? = searchSnapshot.flatMap { snapshot in
    guard let rootContext, snapshot.rootPath == rootContext.rootPath else {
      return nil
    }
    guard snapshot.identity.workspaceID == rootContext.workspaceID,
      snapshot.identity.workspaceTabID == rootContext.workspaceTabID,
      snapshot.identity.sourcePaneContentID == rootContext.sourcePaneContentID,
      snapshot.identity.rootGeneration == rootContext.contextGeneration
    else {
      return nil
    }
    return snapshot
  }
  let treeIsRefreshing =
    !treeState.refreshIdentities.isEmpty
    || {
      if case .loading = treeState.directoryState {
        return true
      }
      return false
    }()

  return FileTreePanelPresentation(
    state: treeState,
    searchSnapshot: compatibleSearchSnapshot,
    isRefreshing: treeIsRefreshing
      || rootContext.map { context in
        searchWorkIdentities.contains { $0.matches(context) }
      } == true,
    compactFailure: fileTreePanelCompactFailure(
      treeState: treeState,
      searchSnapshot: compatibleSearchSnapshot
    )
  )
}

private func fileTreePanelCompactFailure(
  treeState: FileTreePanelState,
  searchSnapshot: FileTreePanelSearchSnapshot?
) -> FileTreePanelCompactFailure? {
  let hasRetainedTreeContent: Bool = {
    if case .loaded = treeState.directoryState {
      return true
    }
    return false
  }()
  if hasRetainedTreeContent, let root = treeState.rootContext?.rootPath,
    treeState.refreshFailures[root] == .unavailable(.remoteUnavailable)
  {
    return FileTreePanelCompactFailure(
      title: FileTreePanelModel.title(.remoteUnavailable),
      detail: FileTreePanelModel.detail(.remoteUnavailable) ?? "")
  }
  let treeFailed = hasRetainedTreeContent && !treeState.refreshFailures.isEmpty
  let searchFailed: Bool = {
    guard let searchSnapshot, searchSnapshot.hasAcceptedQueryPresentation else {
      return false
    }
    if case .failed = searchSnapshot.status {
      return true
    }
    return false
  }()
  guard treeFailed || searchFailed else { return nil }
  let detail =
    treeFailed
    ? (searchFailed
      ? "Some folders and search results could not be refreshed."
      : "Some folders could not be refreshed.")
    : "Search results could not be refreshed."
  return FileTreePanelCompactFailure(title: "Files refresh failed", detail: detail)
}
