import Foundation
import IbudoCommands
import IbudoCore
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension IbudoRuntime {
  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalToolRuntimeCoordinator.terminalContextProviderSnapshot()
  }

  func recordRemoteToolProvider(_ provider: RemoteToolProviderSnapshot?, for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.recordRemoteToolProvider(provider, for: paneID)
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(for: paneID)
  }

  func removeTerminalContextProviders(for paneIDs: [PaneContentID]) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(for: paneIDs)
  }

  func removeTerminalContextProviders(in tabID: WorkspaceTabID) {
    terminalToolRuntimeCoordinator.removeTerminalContextProviders(in: tabID)
  }
}

extension TerminalToolRuntimeCoordinator {
  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviders.snapshot()
  }

  func recordRemoteToolProvider(_ provider: RemoteToolProviderSnapshot?, for paneID: PaneContentID) {
    terminalContextProviders.recordRemoteToolProvider(provider, for: paneID)
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalContextProviders.removeRecordedProviders(for: paneID)
    terminalContextProviderDidMutate()
  }

  func removeTerminalContextProviders(for paneIDs: [PaneContentID]) {
    for paneID in paneIDs {
      removeTerminalContextProviders(for: paneID)
    }
  }

  func removeTerminalContextProviders(in tabID: WorkspaceTabID) {
    guard let store = tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID })
    else {
      return
    }
    for pane in tab.paneContents where pane.kind == .terminal {
      removeTerminalContextProviders(for: pane.id)
    }
  }
}
