import Foundation
import IbudoCore

/// The popup's actions. The availability checks take no context, as the palette
/// passes none for actions that stay on this app.
public struct PanePopupActionHandlers: Sendable {
  public let canOpen: @Sendable () -> Bool
  public let open: @Sendable () -> Void
  public let canPutBack: @Sendable () -> Bool
  public let putBack: @Sendable () -> Void
  public let toggleMinimised: @Sendable () -> Void

  public init(
    canOpen: @escaping @Sendable () -> Bool, open: @escaping @Sendable () -> Void,
    canPutBack: @escaping @Sendable () -> Bool, putBack: @escaping @Sendable () -> Void,
    toggleMinimised: @escaping @Sendable () -> Void
  ) {
    self.canOpen = canOpen
    self.open = open
    self.canPutBack = canPutBack
    self.putBack = putBack
    self.toggleMinimised = toggleMinimised
  }
}

public struct FloatingPaneActionHandlers: Sendable {
  public let canOpen: @Sendable () -> Bool
  public let open: @Sendable (_ program: String?) -> Void
  public let canDock: @Sendable () -> Bool
  public let showDockMenu: @Sendable () -> Void

  public init(
    canOpen: @escaping @Sendable () -> Bool, open: @escaping @Sendable (String?) -> Void,
    canDock: @escaping @Sendable () -> Bool, showDockMenu: @escaping @Sendable () -> Void
  ) {
    self.canOpen = canOpen
    self.open = open
    self.canDock = canDock
    self.showDockMenu = showDockMenu
  }
}

public struct ShellActionHandlers: Sendable {
  public let addServer: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)?
  public let setServerEnabledAvailability: ActionAvailabilityEvaluator?
  public let setServerEnabled: AsyncActionHandler?
  public let openSettings: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)?
  public let editPrograms: (@Sendable (String?) -> ActionDispatchResult)?
  public let panePopup: PanePopupActionHandlers?
  public let floatingPane: FloatingPaneActionHandlers?
  public let openCommandPaletteAvailability: ActionAvailabilityEvaluator
  public let openCommandPalette: @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  public let openPaletteScope: (@Sendable (ActionContextSnapshot, PaletteScope) -> ActionDispatchResult)?
  public let copyActionContextAvailability: ActionAvailabilityEvaluator
  public let copyActionContext: @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  public let showUsageReport: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)?

  public init(
    openCommandPaletteAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openCommandPalette: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult,
    openPaletteScope: (@Sendable (ActionContextSnapshot, PaletteScope) -> ActionDispatchResult)? = nil,
    copyActionContextAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    copyActionContext: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult,
    showUsageReport: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    openSettings: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    addServer: (@Sendable (ActionContextSnapshot) -> ActionDispatchResult)? = nil,
    setServerEnabledAvailability: ActionAvailabilityEvaluator? = nil,
    setServerEnabled: AsyncActionHandler? = nil,
    editPrograms: (@Sendable (String?) -> ActionDispatchResult)? = nil,
    panePopup: PanePopupActionHandlers? = nil,
    floatingPane: FloatingPaneActionHandlers? = nil
  ) {
    self.openSettings = openSettings
    self.editPrograms = editPrograms
    self.panePopup = panePopup
    self.floatingPane = floatingPane
    self.addServer = addServer
    self.setServerEnabledAvailability = setServerEnabledAvailability
    self.setServerEnabled = setServerEnabled
    self.openCommandPaletteAvailability = openCommandPaletteAvailability
    self.openCommandPalette = openCommandPalette
    self.openPaletteScope = openPaletteScope
    self.copyActionContextAvailability = copyActionContextAvailability
    self.copyActionContext = copyActionContext
    self.showUsageReport = showUsageReport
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
  public let settings: AsyncActionHandler?
  public let reloadConfigAvailability: ActionAvailabilityEvaluator
  public let reloadConfig: AsyncActionHandler

  public init(
    settings: AsyncActionHandler? = nil,
    reloadConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    reloadConfig: @escaping AsyncActionHandler
  ) {
    self.settings = settings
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
    reloadConfig: { _, _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Terminal config reload is not available.",
          diagnosticCode: "missing_terminal_config_reload_runtime"
        ))
    }
  )
}
