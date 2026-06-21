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
      "workspace_tab: \(context.workspaceTab?.title ?? "none")",
      "focused_pane: \(context.focusedPane?.title ?? "none")",
      "active_panel: \(context.activePanelMode?.rawValue ?? "none")",
      "selected_panel_item: \(context.selectedPanelItemID ?? "none")",
      "repo: \(context.repo?.root ?? "none")",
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
}
