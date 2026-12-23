import IbudoCore

extension WorkspaceStore {
  /// What a page that comes through SSH pane `id` shows: a closed pane is a lost connection.
  public func sshAttention(of id: PaneContentID) -> SSHConnectionAttention? {
    guard
      let pane = workspace(containingPaneContentID: id)?.tabStore.tabs.lazy
        .flatMap(\.paneContents).first(where: { $0.id == id })
    else { return .lost }
    return pane.sshTerminalContext?.startupProgress?.attention
  }
}

extension WorkspaceTabStore {
  @discardableResult
  public func updateSSHStartupProgress(
    _ progress: SSHStartupProgress?, for paneContentID: PaneContentID
  ) -> Bool {
    guard progress.map({ $0.paneContentID == paneContentID }) ?? true else { return false }
    return updateSSHTerminalContext(for: paneContentID) { context in
      guard case .profile = context.launchIdentity else { return }
      guard let progress else {
        context.startupProgress = nil
        return
      }
      guard let resource = context.serverResource,
        progress.processGeneration == SSHProcessGeneration(managed: resource)
      else { return }
      context.startupProgress = progress
    }
  }
}
