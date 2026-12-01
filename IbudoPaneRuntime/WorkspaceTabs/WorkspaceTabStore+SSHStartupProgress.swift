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
      if progress.isManaged {
        guard let resource = context.serverResource,
          progress.processGeneration == SSHProcessGeneration(managed: resource)
        else { return }
      } else if let current = context.startupProgress {
        guard !current.isManaged else { return }
        guard progress.startedAt >= current.startedAt else { return }
        let replacingProcess = current.processGeneration != progress.processGeneration
        let replacingCapability =
          current.capabilityGeneration != nil
          && current.capabilityGeneration != progress.capabilityGeneration
        if replacingProcess || replacingCapability {
          guard progress.phase == .running(.connecting) else { return }
        }
      }
      context.startupProgress = progress
    }
  }
}
