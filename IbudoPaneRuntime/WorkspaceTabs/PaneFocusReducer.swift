import IbudoCore

public enum PaneFocusResult: Equatable, Sendable {
  case focused(PaneContentID)
  case restored(PaneContentID)
  case unchanged(PaneContentID?)
  case notFound(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case cleared
}

public enum PaneFocusReducer {
  private static let historyLimit = 20

  public static func focus(
    _ paneID: PaneContentID,
    in panes: [PaneContentRecord],
    state: inout WorkspaceTabFocusState
  ) -> PaneFocusResult {
    guard let pane = panes.first(where: { $0.id == paneID }) else {
      return .notFound(paneID)
    }

    state.selectedPaneContentID = pane.id
    if pane.kind.isTerminalLike {
      state.lastFocusedTerminalLikePaneContentID = pane.id
    }
    remember(pane.id, state: &state)
    return .focused(pane.id)
  }

  public static func prune(
    in panes: [PaneContentRecord],
    state: inout WorkspaceTabFocusState
  ) -> PaneFocusResult {
    let validIDs = Set(panes.map(\.id))
    state.focusHistory = bounded(deduplicated(state.focusHistory).filter { validIDs.contains($0) })

    if let terminalLike = state.lastFocusedTerminalLikePaneContentID,
       !panes.contains(where: { $0.id == terminalLike && $0.kind.isTerminalLike }) {
      state.lastFocusedTerminalLikePaneContentID = state.focusHistory
        .compactMap { id in panes.first { $0.id == id && $0.kind.isTerminalLike }?.id }
        .first
    }

    if let focused = state.selectedPaneContentID, validIDs.contains(focused) {
      return .unchanged(focused)
    }

    if let restored = state.focusHistory.first {
      state.selectedPaneContentID = restored
      return .restored(restored)
    }

    if let fallback = panes.first?.id {
      state.selectedPaneContentID = fallback
      remember(fallback, state: &state)
      if panes.first(where: { $0.id == fallback })?.kind.isTerminalLike == true {
        state.lastFocusedTerminalLikePaneContentID = fallback
      }
      return .restored(fallback)
    }

    state.selectedPaneContentID = nil
    state.lastFocusedTerminalLikePaneContentID = nil
    return .cleared
  }

  private static func remember(_ paneID: PaneContentID, state: inout WorkspaceTabFocusState) {
    state.focusHistory = bounded(deduplicated([paneID] + state.focusHistory))
  }

  private static func deduplicated(_ ids: [PaneContentID]) -> [PaneContentID] {
    var seen: Set<PaneContentID> = []
    return ids.filter { seen.insert($0).inserted }
  }

  private static func bounded(_ ids: [PaneContentID]) -> [PaneContentID] {
    Array(ids.prefix(historyLimit))
  }
}
