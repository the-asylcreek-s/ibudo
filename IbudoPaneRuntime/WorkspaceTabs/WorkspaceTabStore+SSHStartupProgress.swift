import IbudoCore

extension WorkspaceTabStore {
  @discardableResult
  public func updateSSHStartupProgress(
    _ progress: SSHStartupProgress, for paneContentID: PaneContentID
  ) -> Bool {
    guard progress.paneContentID == paneContentID else { return false }
    return updateSSHTerminalContext(for: paneContentID) { context in
      guard case .profile = context.launchIdentity else { return }
      if let current = context.startupProgress {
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
