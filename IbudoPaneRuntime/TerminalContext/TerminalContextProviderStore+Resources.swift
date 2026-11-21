import Foundation
import IbudoCore

struct TerminalProviderResourceIdentity: Equatable {
  let remote: RemoteToolResourceIdentity?
  let tmux: TmuxResourceIdentity
  let nvim: NvimResourceIdentity
}

struct TmuxResourceIdentity: Equatable {
  let status: TerminalContextProviderStatus
  let hasLease: Bool
  let socketPath: String?
  let socketName: String?
  let serverPID: Int?
  let sessionID: String?
  let windowID: String?
  let paneID: String?
  let cwd: String?
  let client: TmuxClientSnapshot?

  init(_ provider: TmuxTerminalContextProviderSnapshot, includesCWD: Bool) {
    status = provider.status
    hasLease = provider.lastSeenAt != nil && provider.staleAfter != nil
    socketPath = provider.socketPath
    socketName = provider.socketName
    serverPID = provider.serverPID
    sessionID = provider.activeSessionID
    windowID = provider.activeWindowID
    paneID = provider.effectiveActivePaneID
    cwd = includesCWD ? provider.activePaneCWD : nil
    client = provider.clientIdentity
  }
}

struct NvimResourceIdentity: Equatable {
  let status: TerminalContextProviderStatus
  let hasLease: Bool
  let instanceID: String?
  let rpcAddress: String?
  let surfaceIdentity: NvimTerminalSurfaceIdentity
  let tmuxPaneID: String?
  let cwd: String?

  init(_ provider: NvimTerminalContextProviderSnapshot) {
    status = provider.status
    hasLease = provider.staleAfter != nil
    instanceID = provider.instanceID
    rpcAddress = provider.rpcAddress
    surfaceIdentity = provider.surfaceIdentity
    tmuxPaneID = provider.tmuxPaneID
    cwd = provider.workingDirectory
  }
}

extension RemoteToolProviderSnapshot {
  /// A session with no selected tool and no tmux owner supplies no resource; its arrival or
  /// expiry must not invalidate roots that come from the shell's reported cwd.
  var carriedResourceIdentity: RemoteToolResourceIdentity? {
    let identity = resourceIdentity
    return identity.tool == nil && identity.tmuxTool == nil ? nil : identity
  }
}

extension TerminalContextProviderStoreSnapshot {
  func resourceIdentity(for paneID: PaneContentID, now: Date? = nil) -> TerminalProviderResourceIdentity {
    let tmux = tmuxProvider(for: paneID)
    let nvim = nvimProvider(for: paneID, tmuxProvider: tmux, now: now)
    let nvimOwnsCWD = nvim.status == .available && nvim.instanceID != nil
      && nvim.staleAfter != nil
      && TerminalContextProviderDetailLimits.acceptedLocalCWD(nvim.workingDirectory) != nil
      && (now.map { $0.timeIntervalSince1970 <= (nvim.staleAfter ?? 0) } ?? true)
    return TerminalProviderResourceIdentity(
      remote: remoteToolProvider(for: paneID)?.carriedResourceIdentity,
      tmux: TmuxResourceIdentity(tmux, includesCWD: !nvimOwnsCWD),
      nvim: NvimResourceIdentity(nvim)
    )
  }
}
