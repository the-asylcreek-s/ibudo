import Foundation
import IbudoCore

struct NvimTerminalContextProviderRegistry: Equatable, Sendable {
  private var providersByPaneID:
    [PaneContentID: [NvimTerminalSurfaceIdentity: NvimTerminalContextProviderSnapshot]] = [:]

  func provider(
    for paneID: PaneContentID,
    tmuxProvider: TmuxTerminalContextProviderSnapshot,
    now: Date? = nil
  ) -> NvimTerminalContextProviderSnapshot {
    guard tmuxProvider.status != .notRegistered else {
      guard let provider = providersByPaneID[paneID]?[.local] else {
        return NvimTerminalContextProviderSnapshot()
      }
      guard let now else {
        return provider
      }
      return freshProvider(provider, now: now) ?? NvimTerminalContextProviderSnapshot()
    }
    guard
      tmuxProvider.status == .available,
      let socketPath = tmuxProvider.socketPath,
      !socketPath.isEmpty,
      let serverPID = tmuxProvider.serverPID,
      serverPID > 0,
      tmuxProvider.lastSeenAt != nil,
      let tmuxStaleAfter = tmuxProvider.staleAfter,
      now.map({ $0.timeIntervalSince1970 <= tmuxStaleAfter }) ?? true,
      let tmuxPaneID = tmuxProvider.effectiveActivePaneID
    else {
      return NvimTerminalContextProviderSnapshot()
    }
    let surfaceIdentity = NvimTerminalSurfaceIdentity.tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: socketPath,
        serverPID: serverPID,
        tmuxPaneID: tmuxPaneID
      )
    )
    guard
      let provider = providersByPaneID[paneID]?[surfaceIdentity],
      let provider = freshProvider(provider, now: now)
    else {
      return NvimTerminalContextProviderSnapshot()
    }
    return provider
  }

  func provider(
    for paneID: PaneContentID,
    surfaceIdentity: NvimTerminalSurfaceIdentity
  ) -> NvimTerminalContextProviderSnapshot {
    providersByPaneID[paneID]?[surfaceIdentity] ?? NvimTerminalContextProviderSnapshot()
  }

  func surfaceIdentities(for paneID: PaneContentID) -> [NvimTerminalSurfaceIdentity] {
    guard let providers = providersByPaneID[paneID] else {
      return []
    }
    return Array(providers.keys)
  }

  private func freshProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    now: Date?
  ) -> NvimTerminalContextProviderSnapshot? {
    guard
      provider.status == .available,
      provider.instanceID?.isEmpty == false,
      let staleAfter = provider.staleAfter,
      now.map({ $0.timeIntervalSince1970 <= staleAfter }) ?? true
    else {
      return nil
    }
    return provider
  }

  mutating func register(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let previous = providersByPaneID[paneID]?[provider.surfaceIdentity]
    guard previous != provider else {
      return false
    }
    providersByPaneID[paneID, default: [:]][provider.surfaceIdentity] = provider
    return true
  }

  mutating func update(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    guard
      let recordedProvider = providersByPaneID[paneID]?[provider.surfaceIdentity],
      let recordedInstanceID = recordedProvider.instanceID,
      recordedInstanceID == provider.instanceID,
      recordedProvider != provider
    else {
      return false
    }
    providersByPaneID[paneID]?[provider.surfaceIdentity] = provider
    return true
  }

  mutating func heartbeat(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    lastSeenAt: Date,
    receivedAt: Date,
    staleAfter: TimeInterval,
    for paneID: PaneContentID
  ) -> Bool {
    guard
      var recordedProvider = providersByPaneID[paneID]?[surfaceIdentity],
      recordedProvider.instanceID == instanceID
    else {
      return false
    }
    let didReviveProvider =
      recordedProvider.status != .available
      || recordedProvider.staleAfter == nil
      || recordedProvider.staleAfter.map { receivedAt.timeIntervalSince1970 > $0 } == true

    recordedProvider.status = .available
    recordedProvider.lastSeenAt = lastSeenAt
    recordedProvider.staleAfter = staleAfter
    recordedProvider.unavailableReasons = []
    providersByPaneID[paneID]?[surfaceIdentity] = recordedProvider
    return didReviveProvider
  }

  mutating func unregister(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    for paneID: PaneContentID
  ) -> Bool {
    guard providersByPaneID[paneID]?[surfaceIdentity]?.instanceID == instanceID else {
      return false
    }
    providersByPaneID[paneID]?[surfaceIdentity] = nil
    if providersByPaneID[paneID]?.isEmpty == true {
      providersByPaneID[paneID] = nil
    }
    return true
  }

  mutating func removeProviders(for paneID: PaneContentID) -> Bool {
    providersByPaneID.removeValue(forKey: paneID) != nil
  }
}

extension TmuxTerminalContextProviderSnapshot {
  fileprivate var effectiveActivePaneID: String? {
    if clientIdentity == nil {
      let activePaneIDs = selectablePanes.filter { $0.isActive == true }.map(\.id).filter {
        !$0.isEmpty
      }
      if activePaneIDs.count == 1 {
        return activePaneIDs[0]
      }
    }
    guard let activePaneID, !activePaneID.isEmpty else {
      return nil
    }
    return activePaneID
  }
}
