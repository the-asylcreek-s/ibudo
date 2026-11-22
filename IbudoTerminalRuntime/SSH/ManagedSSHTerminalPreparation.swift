import IbudoCore

public struct ManagedSSHTerminalPreparationRequest: Sendable {
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let paneIndex: Int
  public let launchIdentity: SSHPaneLaunchIdentity
  public let resource: ServerSSHConnectionResource
  public let effectiveConfiguration: EffectiveTerminalConfiguration?

  public init(
    workspaceTabID: WorkspaceTabID, paneContentID: PaneContentID, paneIndex: Int,
    launchIdentity: SSHPaneLaunchIdentity, resource: ServerSSHConnectionResource,
    effectiveConfiguration: EffectiveTerminalConfiguration?
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.launchIdentity = launchIdentity
    self.resource = resource
    self.effectiveConfiguration = effectiveConfiguration
  }
}

@MainActor
public protocol ManagedSSHTerminalRuntimeAdapter: AnyObject {
  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult
}

extension GhosttyTerminalRuntimeAdapter: ManagedSSHTerminalRuntimeAdapter {
  public func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    prepareServerViewer(
      LocalTerminalLaunchRequest(
        workspaceTabID: request.workspaceTabID, paneContentID: request.paneContentID,
        paneIndex: request.paneIndex, requestedCWD: "/",
        effectiveConfiguration: request.effectiveConfiguration),
      managedResource: request.resource, managedGeneration: generation)
  }
}
