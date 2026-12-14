import IbudoCore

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
