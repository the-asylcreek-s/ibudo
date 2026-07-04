import Foundation
import IbudoCore

public struct TmuxRootSearchSource: Sendable {
  public init() {}

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    guard let pane = Self.resolvedTerminalPane(from: context.capturedActionContext),
      pane.tmux.status == .available
    else {
      return []
    }

    return sessionRows(pane) + windowRows(pane) + paneRows(pane)
  }

  private func sessionRows(_ pane: TmuxRootSearchPane) -> [RootSearchRow] {
    guard pane.tmux.tmuxCapabilities.contains(.selectSession),
      let identity = pane.tmux.clientIdentity,
      identity.clientTarget?.isEmpty == false,
      identity.proofSource?.isEmpty == false,
      identity.proofValue?.isEmpty == false,
      identity.sessionID?.isEmpty == false,
      identity.windowID?.isEmpty == false,
      identity.paneID?.isEmpty == false
    else {
      return []
    }

    return pane.tmux.selectableSessions.map { session in
      row(
        id: "tmux-session:\(session.id):\(pane.paneID.rawValue)",
        title: "Tmux Session \(session.name)",
        subtitle: subtitle(active: session.isActive == true, details: [session.id]),
        actionID: "tool.tmux.select_session",
        payload: [
          "tmux_session_id": .string(session.id), "pane_id": .string(pane.paneID.rawValue),
        ],
        searchableText: [session.id, session.name].compactMap { $0 }.joined(separator: " ")
      )
    }
  }

  private func windowRows(_ pane: TmuxRootSearchPane) -> [RootSearchRow] {
    guard pane.tmux.tmuxCapabilities.contains(.selectWindow),
      let activeSessionID = pane.tmux.activeSessionID
    else {
      return []
    }

    return pane.tmux.selectableWindows
      .filter { $0.sessionID == activeSessionID }
      .map { window in
        row(
          id: "tmux-window:\(window.id):\(pane.paneID.rawValue)",
          title: "Tmux Window \(window.name)",
          subtitle: subtitle(
            active: window.isActive == true, details: [window.id, window.index.map(String.init)]),
          actionID: "tool.tmux.select_window",
          payload: [
            "tmux_window_id": .string(window.id), "pane_id": .string(pane.paneID.rawValue),
          ],
          searchableText: [activeSessionID, window.id, window.name]
            .compactMap { $0 }
            .joined(separator: " ")
        )
      }
  }

  private func paneRows(_ pane: TmuxRootSearchPane) -> [RootSearchRow] {
    guard pane.tmux.tmuxCapabilities.contains(.selectPane),
      let activeSessionID = pane.tmux.activeSessionID,
      let activeWindowID = pane.tmux.activeWindowID
    else {
      return []
    }

    return pane.tmux.selectablePanes
      .filter { $0.sessionID == activeSessionID && $0.windowID == activeWindowID }
      .map { tmuxPane in
        let titleParts = [tmuxPane.id, tmuxPane.title].compactMap { $0 }
        return row(
          id: "tmux-pane:\(tmuxPane.id):\(pane.paneID.rawValue)",
          title: "Tmux Pane \(titleParts.joined(separator: " "))",
          subtitle: subtitle(
            active: tmuxPane.isActive == true, details: [tmuxPane.index.map(String.init)]),
          actionID: "tool.tmux.select_pane",
          payload: [
            "tmux_pane_id": .string(tmuxPane.id), "pane_id": .string(pane.paneID.rawValue),
          ],
          searchableText: [
            activeSessionID,
            activeWindowID,
            tmuxPane.id,
            tmuxPane.title,
          ].compactMap { $0 }.joined(separator: " ")
        )
      }
  }

  private func row(
    id: String,
    title: String,
    subtitle: String?,
    actionID: ActionID,
    payload: [String: ActionPayload],
    searchableText: String
  ) -> RootSearchRow {
    RootSearchRow(
      id: id,
      kind: .action,
      title: title,
      subtitle: subtitle,
      category: ActionCategory.terminal.rawValue,
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: nil,
      context: .terminalPane,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: "Select",
        actionID: actionID,
        payload: payload,
        enabled: true
      ),
      secondaryActions: [],
      searchableText: searchableText
    )
  }

  private func subtitle(active: Bool, details: [String?]) -> String? {
    let parts = (active ? ["Active"] : []) + details.compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " - ")
  }

  private static func resolvedTerminalPane(from context: ActionContextSnapshot)
    -> TmuxRootSearchPane?
  {
    if let focusedPane = context.focusedPane,
      focusedPane.kind == .terminal,
      let resolved = focusedPane.resolvedTerminalContext,
      resolved.paneKind == .terminal,
      resolved.paneContentID == focusedPane.id
    {
      return TmuxRootSearchPane(
        paneID: focusedPane.id,
        tmux: resolved.tmux
      )
    }

    if let lastTerminalLikePane = context.lastTerminalLikePane,
      let resolved = lastTerminalLikePane.resolvedTerminalContext,
      resolved.paneKind == .terminal,
      resolved.paneContentID == lastTerminalLikePane.id
    {
      return TmuxRootSearchPane(
        paneID: lastTerminalLikePane.id,
        tmux: resolved.tmux
      )
    }

    return nil
  }
}

private struct TmuxRootSearchPane: Sendable {
  let paneID: PaneContentID
  let tmux: TmuxTerminalContextProviderSnapshot
}
