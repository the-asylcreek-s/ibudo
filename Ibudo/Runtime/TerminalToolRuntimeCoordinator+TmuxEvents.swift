import Foundation
import IbudoCore

extension TerminalToolRuntimeCoordinator {
  func makeTmuxEventForwarder() -> TmuxEventForwarder {
    TmuxEventForwarder(
      runner: tmuxContextProvider.runner,
      isCurrent: { [weak self] binding in
        guard let self, currentPaneKind(for: binding.paneID) == .terminal,
          let hint = terminalContextProviders.tmuxIdentityHint(for: binding.paneID)
        else { return false }
        return hint.socketPath == binding.session.socketPath
          && hint.serverPID == binding.session.serverPID
      },
      isSelected: { [weak self] paneID in
        guard let self, let owner = paneOwner(for: paneID),
          owner.tabStore === selectedWorkspaceTabStore
        else { return false }
        return owner.tabStore.terminalPaneLocation(for: paneID)?.isSelected == true
      },
      deliver: { [weak self] event, tmuxPaneID, paneID, isActive in
        self?.terminalMetadataCoordinator.handleTmuxEvent(
          event, from: tmuxPaneID, for: paneID, isActivePane: isActive)
      },
      clientChanged: { [weak self] paneID in
        self?.scheduleTmuxContextRefreshIfNeeded(for: paneID, refreshEvenIfAvailable: true)
      })
  }
}
