import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension TmuxTerminalContextProviderSnapshot {
  private var soleActiveSelectablePaneID: String? {
    let activePaneIDs = selectablePanes.filter { $0.isActive == true }.map(\.id).filter {
      !$0.isEmpty
    }
    return activePaneIDs.count == 1 ? activePaneIDs[0] : nil
  }

  func normalizedActivePaneProvider() -> TmuxTerminalContextProviderSnapshot {
    guard
      clientIdentity == nil,
      let soleActiveSelectablePaneID,
      activePaneID != soleActiveSelectablePaneID,
      let activePane = selectablePanes.first(where: { $0.id == soleActiveSelectablePaneID })
    else {
      return self
    }
    var provider = self
    provider.activePaneID = activePane.id
    provider.activePaneCWD = activePane.cwd
    provider.activePaneCurrentCommand = activePane.currentCommand
    provider.activePanePID = activePane.pid
    return provider
  }

}

struct TmuxRuntimeServerSelector {
  let argv: [String]

  init?(provider: TmuxTerminalContextProviderSnapshot) {
    if let socketPath = provider.socketPath, !socketPath.isEmpty {
      argv = ["-S", socketPath]
      return
    }
    if let socketName = provider.socketName, !socketName.isEmpty {
      argv = ["-L", socketName]
      return
    }
    return nil
  }
}
