import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

extension TerminalRuntimeRegistry {
  public func bindManagedSSHGitTransport(
    _ factory:
      @escaping @MainActor (ServerSSHConnectionResource, String, GitRemoteExecutionReceipt) throws
      -> any GitRemoteTransporting
  ) {
    managedSSHGitTransport = factory
  }

  public func captureGitExecution(
    context: ResolvedTerminalContextSnapshot
  ) throws -> (GitRemoteExecutionReceipt, any GitRemoteTransporting, @MainActor () -> Bool) {
    try captureGitExecution(target: context.contextTarget)
  }

  public func captureGitExecution(
    target: TerminalContextTarget
  ) throws -> (GitRemoteExecutionReceipt, any GitRemoteTransporting, @MainActor () -> Bool) {
    let source = try captureRemoteResourceSource(target: target, root: target.path ?? "/")
    guard let binding = sshRemoteCWDBindings[target.paneContentID],
      let receipt = GitRemoteExecutionReceipt(
        endpoint: .ssh(binding.launchIdentity), terminalTarget: target)
    else { throw GitRemoteTransportError.unavailable }
    guard let resource = binding.managedResource, let factory = managedSSHGitTransport,
      let sessionID = target.remoteCapabilitySessionID
    else { throw GitRemoteTransportError.unavailable }
    let transport = try factory(resource, sessionID, receipt)
    return (
      receipt, transport, { [weak self] in self?.isCurrentRemotePreviewSource(source) == true }
    )
  }
}
