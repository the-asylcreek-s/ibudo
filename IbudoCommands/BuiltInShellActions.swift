import Foundation
import IbudoCore

public struct ShellActionHandlers: Sendable {
  public let openCommandPaletteAvailability: ActionAvailabilityEvaluator
  public let openCommandPalette: @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  public let copyActionContextAvailability: ActionAvailabilityEvaluator
  public let copyActionContext: @Sendable (ActionContextSnapshot) -> ActionDispatchResult

  public init(
    openCommandPaletteAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openCommandPalette: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult,
    copyActionContextAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    copyActionContext: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  ) {
    self.openCommandPaletteAvailability = openCommandPaletteAvailability
    self.openCommandPalette = openCommandPalette
    self.copyActionContextAvailability = copyActionContextAvailability
    self.copyActionContext = copyActionContext
  }

  public static let unavailable = ShellActionHandlers(
    openCommandPaletteAvailability: { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Command palette UI is not available yet.",
          diagnosticCode: "missing_command_palette_ui"
        ))
    },
    openCommandPalette: { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Command palette UI is not available.",
          diagnosticCode: "missing_command_palette_ui"
        ))
    },
    copyActionContextAvailability: { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    },
    copyActionContext: { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available.",
          diagnosticCode: "missing_action_context_copy"
        ))
    }
  )
}

public struct TerminalConfigActionHandlers: Sendable {
  public let reloadConfigAvailability: ActionAvailabilityEvaluator
  public let reloadConfig: @Sendable (ActionContextSnapshot) -> ActionDispatchResult

  public init(
    reloadConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    reloadConfig: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  ) {
    self.reloadConfigAvailability = reloadConfigAvailability
    self.reloadConfig = reloadConfig
  }

  public static let unavailable = TerminalConfigActionHandlers(
    reloadConfigAvailability: { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Terminal config reload is not available yet.",
          diagnosticCode: "missing_terminal_config_reload_runtime"
        ))
    },
    reloadConfig: { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Terminal config reload is not available.",
          diagnosticCode: "missing_terminal_config_reload_runtime"
        ))
    }
  )
}

public enum ShellActionContextFormatter {
  public static func format(_ context: ActionContextSnapshot) -> String {
    let lines = [
      "window: \(context.focusedWindowID ?? "none")",
      "modal: \(context.modalState ?? "none")",
      "config: \(context.configState ?? "none")",
      "keymap: \(context.keymapState ?? "none")",
      "workspace: \(formatWorkspace(context.workspace))",
      "workspace_tab: \(formatWorkspaceTab(context))",
      "keyboard_owner_pane: \(formatPane(context.keyboardOwnerPane))",
      "selected_pane: \(formatPane(context.selectedOrCurrentPane))",
      "delivery_target_pane: \(formatPane(context.commandDeliveryTargetPane))",
      "tmux: \(formatTmux(context))",
      "remote_bridge: \(formatRemoteBridge(context))",
      "active_panel: \(context.activePanelMode?.rawValue ?? "none")",
      "selected_panel_item: \(context.selectedPanelItemID ?? "none")",
      "repo: \(formatRepo(context.repo))",
    ]

    let text = lines.joined(separator: "\n")
    return text.count <= 3_900 ? text : String(text.prefix(3_900))
  }

  private static func formatWorkspace(_ workspace: WorkspaceActionContext?) -> String {
    guard let workspace else {
      return "none"
    }
    return "\(workspace.name) (\(workspace.id.rawValue), index \(workspace.index))"
  }

  private static func formatRepo(_ repo: RepoActionContext?) -> String {
    guard let repo else {
      return "none"
    }
    let name = URL(fileURLWithPath: repo.root).lastPathComponent
    return [
      "root_name=\(bounded(name.isEmpty ? nil : name))",
      "branch=\(bounded(repo.branch))",
      "staged=\(repo.hasStagedChanges)",
      "unstaged=\(repo.hasUnstagedChanges)",
    ].joined(separator: " ")
  }

  private static func formatPane(_ pane: PaneActionContext?) -> String {
    guard let pane else { return "none" }
    return pane.kind == .sshTerminal ? PaneKind.sshTerminal.rawValue : pane.title
  }

  private static func formatWorkspaceTab(_ context: ActionContextSnapshot) -> String {
    let titleSourcePane = context.selectedOrCurrentPane ?? context.commandDeliveryTargetPane
    let targetsSSH =
      titleSourcePane?.kind == .sshTerminal
      || (titleSourcePane == nil
        && context.lastTerminalLikePane?.resolvedTerminalContext?.paneKind == .sshTerminal)
    return targetsSSH ? PaneKind.sshTerminal.rawValue : context.workspaceTab?.title ?? "none"
  }

  private static func formatTmux(_ context: ActionContextSnapshot) -> String {
    guard let tmux = tmuxProvider(from: context) else {
      return "none"
    }
    return [
      "status=\(tmux.status.rawValue)",
      "active_session=\(bounded(tmux.activeSessionID))",
      "active_window=\(bounded(tmux.activeWindowID))",
      "active_pane=\(bounded(tmux.activePaneID))",
      "current_command=\(bounded(tmux.activePaneCurrentCommand))",
      "current_path=\(bounded(tmux.activePaneCWD))",
      "pane_pid=\(tmux.activePanePID.map(String.init) ?? "none")",
      "diagnostics=\(formatDetails(tmux.toolContext?.displayDetails))",
    ].joined(separator: " ")
  }

  private static func formatRemoteBridge(_ context: ActionContextSnapshot) -> String {
    let resolved =
      context.commandDeliveryTargetPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext
    guard resolved?.paneKind == .sshTerminal else { return "not_applicable" }
    guard let snapshot = resolved?.remoteTools else { return "unavailable" }
    let kinds = Set(snapshot.registrations.map { $0.address.toolKind.rawValue }).sorted()
    return [
      "status=\(snapshot.isFresh(at: Date()) ? "available" : "stale")",
      "tools=\(kinds.joined(separator: ","))",
      "count=\(min(snapshot.registrations.count, 64))",
      "has_generation=\(!snapshot.address.connectionGeneration.isEmpty)",
    ].joined(separator: " ")
  }

  private static func tmuxProvider(
    from context: ActionContextSnapshot
  ) -> TmuxTerminalContextProviderSnapshot? {
    if let resolved = context.commandDeliveryTargetPane?.resolvedTerminalContext {
      return resolved.tmux
    }
    return context.lastTerminalLikePane?.resolvedTerminalContext?.tmux
  }

  private static func bounded(_ value: String?) -> String {
    TerminalContextProviderDetailLimits.bounded(value) ?? "none"
  }

  private static func formatDetails(_ details: [String]?) -> String {
    guard let details, !details.isEmpty else {
      return "none"
    }
    return details.map { bounded($0) }.joined(separator: ",")
  }
}
