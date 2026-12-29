import IbudoCore

/// What a changed layout asks of the floating pane.
public enum FloatingPaneStep: Equatable, Sendable {
  case keep
  case gone
  /// No other tab is left behind it.
  case becomesOrdinary
  /// Its shell ended and the server put a new one in its place.
  case replaced
  /// Panes opened from it, which belong behind it.
  case moveOut([PaneContentID])
}

extension WorkspaceTabStore {
  /// The tabs the strip, next, previous and goto know.
  public var visibleTabs: [WorkspaceTabRecord] {
    tabs.filter { $0.id != floatingTabID }
  }

  public func floatingStep(_ paneID: PaneContentID) -> FloatingPaneStep {
    guard let tab = tabs.first(where: { $0.id == floatingTabID }) else { return .gone }
    guard tabs.count > 1 else { return .becomesOrdinary }
    guard tab.paneContents.contains(where: { $0.id == paneID }) else { return .replaced }
    let others = tab.paneContents.map(\.id).filter { $0 != paneID }
    return others.isEmpty ? .keep : .moveOut(others)
  }
}
