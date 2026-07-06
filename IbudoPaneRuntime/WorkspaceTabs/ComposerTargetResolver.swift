import IbudoCore

public enum ComposerTargetResolver {
  public static func resolve(
    tabs: [WorkspaceTabRecord],
    selectedTabID: WorkspaceTabID?,
    tabID explicitTabID: WorkspaceTabID? = nil
  ) -> ComposerTargetAvailability {
    guard let tabID = explicitTabID ?? selectedTabID,
      let tab = tabs.first(where: { $0.id == tabID })
    else {
      return .unavailable(.noWorkspaceTab)
    }

    guard let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID else {
      return .unavailable(.noTerminalLikeTarget)
    }

    guard let pane = tab.paneContents.first(where: { $0.id == paneID }) else {
      return .unavailable(.staleTerminalLikeTarget)
    }

    guard pane.kind.isTerminalLike,
      let capabilities = ComposerTargetCapabilities.forPaneKind(pane.kind)
    else {
      return .unavailable(.staleTerminalLikeTarget)
    }

    return .available(
      ComposerTarget(
        workspaceTabID: tab.id,
        paneContentID: pane.id,
        paneIndex: pane.displayIndex,
        paneKind: pane.kind,
        displayName: pane.effectiveTitle,
        localCWD: pane.terminalContext?.effectiveCWD,
        capabilities: capabilities
      )
    )
  }
}
