import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

enum SSHRemoteFilesContextValidation {
  static func accepts(
    target: TerminalContextTarget, root: String,
    processGeneration: SSHProcessGeneration, launchIdentity: SSHPaneLaunchIdentity,
    cwd: SSHRemoteCWDSnapshot?, fallback: RemoteLocation? = nil, tools: RemoteToolProviderSnapshot?
  ) -> Bool {
    guard target.locality == .remote,
      target.path.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
    else { return false }
    if let address = target.remoteTool {
      guard let tools, tools.isFresh(at: Date()), tools.address == target.remoteSession,
        address.session == tools.address,
        tools.address.remoteCapabilitySessionID == target.remoteCapabilitySessionID,
        tools.address.paneContentID == target.paneContentID.rawValue,
        (address.toolKind == .nvim && target.cwdSource == .nvimPlugin)
          || (address.toolKind == .tmux && target.cwdSource == .tmuxActivePane)
      else { return false }
      return tools.registrations.contains {
        $0.address == address && $0.registrationGeneration == target.registrationGeneration
          && $0.isCurrent && $0.cwd.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
      }
    }
    guard target.cwdSource == .sshRemote else { return false }
    // The helper's kernel directory for the shell in front, from this capability session.
    if let fallback, fallback.trust == .reported,
      fallback.path.map({ SSHRemoteFilesRequest.pathsEqual($0, root) }) == true
    {
      return true
    }
    guard let cwd,
      cwd.paneContentID == target.paneContentID,
      cwd.processGeneration == processGeneration,
      cwd.capabilityConnectionGeneration == target.remoteConnectionGeneration,
      cwd.remoteCapabilitySessionID == target.remoteCapabilitySessionID,
      cwd.location.trust == .reported,
      cwd.location.path.map { SSHRemoteFilesRequest.pathsEqual($0, root) } == true
    else { return false }
    return true
  }

  static func error(_ error: Error) -> SSHRemoteFilesError {
    if let error = error as? SSHRemoteFilesError { return error }
    if error is CancellationError { return .cancelled }
    if let error = error as? RemoteCapabilityFrameValidationError {
      switch error {
      case .deadline: return .deadline
      case .postCancellation: return .cancelled
      case .staleGeneration: return .staleContext
      default: return .protocolFailure
      }
    }
    return .helperFailure
  }
}
