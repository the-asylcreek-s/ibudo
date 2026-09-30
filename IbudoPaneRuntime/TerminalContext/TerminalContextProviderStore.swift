import Foundation
import IbudoCore

public struct TerminalContextProviderStoreSnapshot: Equatable, Sendable {
  public let generation: UInt64
  private let generationsByPaneID: [PaneContentID: UInt64]
  private let tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot]
  private let remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot]
  private let nvimProviderRegistry: NvimTerminalContextProviderRegistry

  init(
    generation: UInt64 = 0,
    generationsByPaneID: [PaneContentID: UInt64] = [:],
    remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot] = [:],
    tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot] = [:],
    nvimProviderRegistry: NvimTerminalContextProviderRegistry = .init()
  ) {
    self.generation = generation
    self.generationsByPaneID = generationsByPaneID
    self.remoteToolProviders = remoteToolProviders
    self.tmuxProvidersByPaneID = tmuxProvidersByPaneID
    self.nvimProviderRegistry = nvimProviderRegistry
  }

  public func generation(for paneID: PaneContentID) -> UInt64 {
    generationsByPaneID[paneID] ?? 0
  }

  public func remoteToolProvider(for paneID: PaneContentID) -> RemoteToolProviderSnapshot? {
    remoteToolProviders[paneID]
  }

  public func tmuxProvider(for paneID: PaneContentID) -> TmuxTerminalContextProviderSnapshot {
    tmuxProvidersByPaneID[paneID] ?? TmuxTerminalContextProviderSnapshot()
  }

  public func nvimProvider(for paneID: PaneContentID) -> NvimTerminalContextProviderSnapshot {
    nvimProvider(
      for: paneID,
      tmuxProvider: tmuxProvidersByPaneID[paneID] ?? TmuxTerminalContextProviderSnapshot(),
      now: Date()
    )
  }

  @_spi(TerminalContextProviderWriters) public func nvimProvider(
    for paneID: PaneContentID,
    surfaceIdentity: NvimTerminalSurfaceIdentity
  ) -> NvimTerminalContextProviderSnapshot {
    nvimProviderRegistry.provider(for: paneID, surfaceIdentity: surfaceIdentity)
  }

  @_spi(TerminalContextProviderWriters) public func nvimSurfaceIdentities(
    for paneID: PaneContentID
  ) -> [NvimTerminalSurfaceIdentity] {
    nvimProviderRegistry.surfaceIdentities(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public func nvimProvider(
    for paneID: PaneContentID,
    tmuxProvider: TmuxTerminalContextProviderSnapshot,
    now: Date? = nil
  ) -> NvimTerminalContextProviderSnapshot {
    nvimProviderRegistry.provider(
      for: paneID,
      tmuxProvider: tmuxProvider,
      now: now
    )
  }
}

public struct TerminalContextProviderStore: Equatable, Sendable {
  public private(set) var generation: UInt64
  private var generationsByPaneID: [PaneContentID: UInt64]
  private var tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot]
  private var remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot]
  private var nvimProviderRegistry: NvimTerminalContextProviderRegistry

  public init() {
    self.generation = 0
    self.generationsByPaneID = [:]
    self.remoteToolProviders = [:]
    self.tmuxProvidersByPaneID = [:]
    self.nvimProviderRegistry = .init()
  }

  init(
    generation: UInt64 = 0,
    generationsByPaneID: [PaneContentID: UInt64] = [:],
    remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot] = [:],
    tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot] = [:],
    nvimProviderRegistry: NvimTerminalContextProviderRegistry = .init()
  ) {
    self.generation = generation
    self.generationsByPaneID = generationsByPaneID
    self.remoteToolProviders = remoteToolProviders
    self.tmuxProvidersByPaneID = tmuxProvidersByPaneID
    self.nvimProviderRegistry = nvimProviderRegistry
  }

  public func snapshot() -> TerminalContextProviderStoreSnapshot {
    TerminalContextProviderStoreSnapshot(
      generation: generation,
      generationsByPaneID: generationsByPaneID,
      remoteToolProviders: remoteToolProviders,
      tmuxProvidersByPaneID: tmuxProvidersByPaneID,
      nvimProviderRegistry: nvimProviderRegistry
    )
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordRemoteToolProvider(
    _ provider: RemoteToolProviderSnapshot?,
    for paneID: PaneContentID
  ) {
    let previous = remoteToolProviders[paneID]
    guard previous != provider else { return }
    remoteToolProviders[paneID] = provider
    guard previous?.address != provider?.address
      || previous?.registrations != provider?.registrations
    else { return }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    let previousProvider = tmuxProvidersByPaneID[paneID]
    guard previousProvider != provider else {
      return
    }

    tmuxProvidersByPaneID[paneID] = provider
    if var previousProvider {
      previousProvider.lastSeenAt = provider.lastSeenAt
      previousProvider.staleAfter = provider.staleAfter
      guard previousProvider != provider else { return }
    }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    recordNvimRegistration(provider, for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    guard nvimProviderRegistry.register(provider, for: paneID) else {
      return
    }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordNvimUpdate(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    guard nvimProviderRegistry.update(provider, for: paneID) else {
      return
    }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordNvimHeartbeat(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    lastSeenAt: Date,
    receivedAt: Date,
    staleAfter: TimeInterval,
    for paneID: PaneContentID
  ) {
    if nvimProviderRegistry.heartbeat(
      surfaceIdentity: surfaceIdentity,
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      receivedAt: receivedAt,
      staleAfter: staleAfter,
      for: paneID
    ) {
      advanceGeneration(for: paneID)
    }
  }

  @_spi(TerminalContextProviderWriters) public mutating func unregisterNvimProvider(
    surfaceIdentity: NvimTerminalSurfaceIdentity,
    instanceID: String,
    for paneID: PaneContentID
  ) {
    guard
      nvimProviderRegistry.unregister(
        surfaceIdentity: surfaceIdentity,
        instanceID: instanceID,
        for: paneID
      )
    else {
      return
    }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func removeTmuxProvider(
    for paneID: PaneContentID
  ) {
    guard tmuxProvidersByPaneID[paneID] != nil else {
      return
    }

    tmuxProvidersByPaneID[paneID] = nil
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func removeRecordedProviders(
    for paneID: PaneContentID
  ) {
    removeProviders(for: paneID)
  }

  mutating func setTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    recordTmuxProvider(provider, for: paneID)
  }

  mutating func setNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    recordNvimProvider(provider, for: paneID)
  }

  mutating func removeProviders(for paneID: PaneContentID) {
    let didRemoveRemoteProvider = remoteToolProviders.removeValue(forKey: paneID) != nil
    let didRemoveTmuxProvider = tmuxProvidersByPaneID.removeValue(forKey: paneID) != nil
    let didRemoveNvimProvider = nvimProviderRegistry.removeProviders(for: paneID)
    guard didRemoveRemoteProvider || didRemoveTmuxProvider || didRemoveNvimProvider else {
      return
    }
    advanceGeneration(for: paneID)
  }

  private mutating func advanceGeneration(for paneID: PaneContentID) {
    generation &+= 1
    generationsByPaneID[paneID] = generation
  }
}
