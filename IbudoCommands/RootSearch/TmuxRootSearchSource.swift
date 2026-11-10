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
        usageID: pane.usageID(kind: "session", target: session.id),
        title: switchTitle("tmux session", label: displayLabel(session.name)),
        subtitle: session.isActive == true ? "Current session" : "Session",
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
          usageID: pane.usageID(kind: "window", target: window.id),
          title: switchTitle("tmux window", label: windowLabel(window)),
          subtitle: windowSubtitle(window),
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
        return row(
          id: "tmux-pane:\(tmuxPane.id):\(pane.paneID.rawValue)",
          usageID: pane.usageID(kind: "pane", target: tmuxPane.id),
          title: switchTitle("tmux pane", label: paneLabel(tmuxPane)),
          subtitle: paneSubtitle(tmuxPane, windowName: activeWindowName(pane.tmux)),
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
    usageID: ActionID,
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
        title: "Switch",
        actionID: actionID,
        payload: payload,
        enabled: true
      ),
      secondaryActions: [],
      searchableText: searchableText,
      usageID: usageID
    )
  }

  private func switchTitle(_ target: String, label: String?) -> String {
    guard let label else {
      return "Switch to \(target)"
    }
    return "Switch to \(target): \(label)"
  }

  private func windowLabel(_ window: TmuxWindowSnapshot) -> String? {
    displayLabel(window.name) ?? numberedLabel("Window", index: window.index)
  }

  private func paneLabel(_ pane: TmuxPaneSnapshot) -> String? {
    displayLabel(pane.title) ?? numberedLabel("Pane", index: pane.index)
  }

  private func windowSubtitle(_ window: TmuxWindowSnapshot) -> String {
    if window.isActive == true {
      return "Current window"
    }
    return numberedLabel("Window", index: window.index) ?? "Window"
  }

  private func paneSubtitle(_ pane: TmuxPaneSnapshot, windowName: String?) -> String {
    let paneText =
      if pane.isActive == true {
        "Current pane"
      } else {
        numberedLabel("Pane", index: pane.index) ?? "Pane"
      }

    guard let windowName else {
      return paneText
    }
    return "\(paneText) in \(windowName)"
  }

  private func activeWindowName(_ tmux: TmuxTerminalContextProviderSnapshot) -> String? {
    displayLabel(tmux.activeWindowName)
      ?? tmux.selectableWindows
      .first { $0.id == tmux.activeWindowID }
      .flatMap { displayLabel($0.name) }
  }

  private func numberedLabel(_ prefix: String, index: Int?) -> String? {
    index.map { "\(prefix) \($0)" }
  }

  private func displayLabel(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }
    return trimmed
  }

  private static func resolvedTerminalPane(from context: ActionContextSnapshot)
    -> TmuxRootSearchPane?
  {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind == .terminal,
      let resolved = deliveryTargetPane.resolvedTerminalContext,
      resolved.paneKind == .terminal,
      resolved.paneContentID == deliveryTargetPane.id
    {
      return TmuxRootSearchPane(
        paneID: deliveryTargetPane.id,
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

  func usageID(kind: String, target: String) -> ActionID {
    let server = tmux.socketPath ?? tmux.socketName ?? "pane:\(paneID.rawValue)"
    return RootSearchRow.itemUsageID(
      "tmux", server, tmux.serverPID.map(String.init) ?? "", kind, target)
  }
}
