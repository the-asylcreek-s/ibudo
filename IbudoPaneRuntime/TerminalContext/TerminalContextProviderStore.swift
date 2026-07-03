import IbudoCore

public struct TerminalContextProviderStoreSnapshot: Equatable, Sendable {
  public let generation: UInt64
  private let tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot]
  private let nvimProvidersByPaneID: [PaneContentID: NvimTerminalContextProviderSnapshot]

  init(
    generation: UInt64 = 0,
    tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot] = [:],
    nvimProvidersByPaneID: [PaneContentID: NvimTerminalContextProviderSnapshot] = [:]
  ) {
    self.generation = generation
    self.tmuxProvidersByPaneID = tmuxProvidersByPaneID
    self.nvimProvidersByPaneID = nvimProvidersByPaneID
  }

  public func tmuxProvider(for paneID: PaneContentID) -> TmuxTerminalContextProviderSnapshot {
    tmuxProvidersByPaneID[paneID] ?? TmuxTerminalContextProviderSnapshot()
  }

  public func nvimProvider(for paneID: PaneContentID) -> NvimTerminalContextProviderSnapshot {
    nvimProvidersByPaneID[paneID] ?? NvimTerminalContextProviderSnapshot()
  }
}

public struct TerminalContextProviderStore: Equatable, Sendable {
  public private(set) var generation: UInt64
  private var tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot]
  private var nvimProvidersByPaneID: [PaneContentID: NvimTerminalContextProviderSnapshot]

  public init() {
    self.generation = 0
    self.tmuxProvidersByPaneID = [:]
    self.nvimProvidersByPaneID = [:]
  }

  init(
    generation: UInt64 = 0,
    tmuxProvidersByPaneID: [PaneContentID: TmuxTerminalContextProviderSnapshot] = [:],
    nvimProvidersByPaneID: [PaneContentID: NvimTerminalContextProviderSnapshot] = [:]
  ) {
    self.generation = generation
    self.tmuxProvidersByPaneID = tmuxProvidersByPaneID
    self.nvimProvidersByPaneID = nvimProvidersByPaneID
  }

  public func snapshot() -> TerminalContextProviderStoreSnapshot {
    TerminalContextProviderStoreSnapshot(
      generation: generation,
      tmuxProvidersByPaneID: tmuxProvidersByPaneID,
      nvimProvidersByPaneID: nvimProvidersByPaneID
    )
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordTmuxProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    tmuxProvidersByPaneID[paneID] = provider
    advanceGeneration()
  }

  @_spi(TerminalContextProviderWriters) public mutating func recordNvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    nvimProvidersByPaneID[paneID] = provider
    advanceGeneration()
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
    let didRemoveProvider =
      tmuxProvidersByPaneID[paneID] != nil || nvimProvidersByPaneID[paneID] != nil
    guard didRemoveProvider else {
      return
    }

    tmuxProvidersByPaneID[paneID] = nil
    nvimProvidersByPaneID[paneID] = nil
    advanceGeneration()
  }

  private mutating func advanceGeneration() {
    generation &+= 1
  }
}
