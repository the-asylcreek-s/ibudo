import Foundation

/// Resource ownership excludes display metadata and action-specific capability grants.
public struct RemoteToolResourceIdentity: Equatable, Sendable {
  public let session: RemoteToolSessionAddress
  public let tool: RemoteToolContextAddress?
  public let registrationID: String?
  public let registrationGeneration: UInt64?
  public let cwd: String?
  public let tmuxTool: RemoteToolContextAddress?
  public let tmuxRegistrationID: String?
  public let tmuxRegistrationGeneration: UInt64?
  public let tmuxServerID: String?
  public let tmuxSessionID: String?
  public let tmuxWindowID: String?
  public let tmuxPaneID: String?
  public let containingTmuxPaneID: String?
}

extension RemoteToolProviderSnapshot {
  public var selectedResourceTool: RemoteToolRegistration? {
    for kind in [RemoteToolKind.nvim, .tmux] {
      let candidates = registrations.filter {
        $0.address.session == address && $0.address.toolKind == kind
          && $0.isCurrent && ResolvedTerminalContextSnapshot.acceptedRemotePath($0.cwd)
      }
      if candidates.count == 1 { return candidates[0] }
    }
    return nil
  }

  public var resourceIdentity: RemoteToolResourceIdentity {
    let selected = selectedResourceTool
    let tmuxCandidates = registrations.filter {
      $0.address.session == address && $0.address.toolKind == .tmux && $0.isCurrent
    }
    let tmux = tmuxCandidates.count == 1 ? tmuxCandidates[0] : nil
    return RemoteToolResourceIdentity(
      session: address, tool: selected?.address,
      registrationID: selected?.registrationID,
      registrationGeneration: selected?.registrationGeneration, cwd: selected?.cwd,
      tmuxTool: tmux?.address, tmuxRegistrationID: tmux?.registrationID,
      tmuxRegistrationGeneration: tmux?.registrationGeneration,
      tmuxServerID: tmux?.tmux?.serverID, tmuxSessionID: tmux?.tmux?.sessionID,
      tmuxWindowID: tmux?.tmux?.windowID, tmuxPaneID: tmux?.tmux?.paneID,
      containingTmuxPaneID: selected?.tmuxPaneID
    )
  }
}

extension ResolvedTerminalContextSnapshot {
  /// Older serialized snapshots and fixtures carry only the original provider generation.
  public var resourceGeneration: UInt64? { providerResourceGeneration ?? providerGeneration }
}
