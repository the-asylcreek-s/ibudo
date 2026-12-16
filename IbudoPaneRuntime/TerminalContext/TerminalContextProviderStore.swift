import Foundation
import IbudoCore

public struct TerminalContextProviderStoreSnapshot: Equatable, Sendable {
  public let generation: UInt64
  private let generationsByPaneID: [PaneContentID: UInt64]
  private let resourceGenerationsByPaneID: [PaneContentID: UInt64]
  private let remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot]

  init(
    generation: UInt64 = 0,
    generationsByPaneID: [PaneContentID: UInt64] = [:],
    resourceGenerationsByPaneID: [PaneContentID: UInt64] = [:],
    remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot] = [:]
  ) {
    self.generation = generation
    self.generationsByPaneID = generationsByPaneID
    self.resourceGenerationsByPaneID = resourceGenerationsByPaneID
    self.remoteToolProviders = remoteToolProviders
  }

  public func resourceGeneration(for paneID: PaneContentID) -> UInt64 {
    resourceGenerationsByPaneID[paneID] ?? 0
  }

  public func generation(for paneID: PaneContentID) -> UInt64 {
    generationsByPaneID[paneID] ?? 0
  }

  public func remoteToolProvider(for paneID: PaneContentID) -> RemoteToolProviderSnapshot? {
    remoteToolProviders[paneID]
  }
}

public struct TerminalContextProviderStore: Equatable, Sendable {
  public private(set) var generation: UInt64
  private var generationsByPaneID: [PaneContentID: UInt64]
  private var resourceGenerationsByPaneID: [PaneContentID: UInt64]
  private var remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot]

  public init() {
    self.generation = 0
    self.generationsByPaneID = [:]
    self.resourceGenerationsByPaneID = [:]
    self.remoteToolProviders = [:]
  }

  init(
    generation: UInt64 = 0,
    generationsByPaneID: [PaneContentID: UInt64] = [:],
    resourceGenerationsByPaneID: [PaneContentID: UInt64] = [:],
    remoteToolProviders: [PaneContentID: RemoteToolProviderSnapshot] = [:]
  ) {
    self.generation = generation
    self.generationsByPaneID = generationsByPaneID
    self.resourceGenerationsByPaneID = resourceGenerationsByPaneID
    self.remoteToolProviders = remoteToolProviders
  }

  public func snapshot() -> TerminalContextProviderStoreSnapshot {
    TerminalContextProviderStoreSnapshot(
      generation: generation,
      generationsByPaneID: generationsByPaneID,
      resourceGenerationsByPaneID: resourceGenerationsByPaneID,
      remoteToolProviders: remoteToolProviders
    )
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordRemoteToolProvider(
    _ provider: RemoteToolProviderSnapshot?,
    for paneID: PaneContentID
  ) {
    let previousResource = snapshot().resourceIdentity(for: paneID)
    defer { advanceResourceGenerationIfNeeded(from: previousResource, for: paneID) }
    let previous = remoteToolProviders[paneID]
    guard previous != provider else { return }
    remoteToolProviders[paneID] = provider
    let revived = previous.map { old in provider.map { !old.isFresh(at: $0.receivedAt) } ?? false } ?? false
    if revived, previous?.carriedResourceIdentity != nil || provider?.carriedResourceIdentity != nil {
      advanceResourceGeneration(for: paneID)
    }
    guard revived || previous?.address != provider?.address
      || previous?.registrations != provider?.registrations
    else { return }
    advanceGeneration(for: paneID)
  }

  @_spi(TerminalContextProviderWriters) public mutating func removeRecordedProviders(
    for paneID: PaneContentID
  ) {
    removeProviders(for: paneID)
  }

  mutating func removeProviders(for paneID: PaneContentID) {
    let previousResource = snapshot().resourceIdentity(for: paneID)
    defer { advanceResourceGenerationIfNeeded(from: previousResource, for: paneID) }
    guard remoteToolProviders.removeValue(forKey: paneID) != nil else {
      return
    }
    advanceGeneration(for: paneID)
  }

  private mutating func advanceResourceGenerationIfNeeded(
    from previous: RemoteToolResourceIdentity?, for paneID: PaneContentID
  ) {
    if previous != snapshot().resourceIdentity(for: paneID) {
      advanceResourceGeneration(for: paneID)
    }
  }

  private mutating func advanceResourceGeneration(for paneID: PaneContentID) {
    resourceGenerationsByPaneID[paneID, default: 0] &+= 1
  }

  private mutating func advanceGeneration(for paneID: PaneContentID) {
    generation &+= 1
    generationsByPaneID[paneID] = generation
  }
}
