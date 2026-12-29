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

/// Where the floating pane can be docked, in the order of its Dock menu.
public enum FloatingPaneDock: CaseIterable, Sendable {
  case pane
  case splitRight
  case splitDown
  case tab

  public var title: String {
    switch self {
    case .pane: "New Pane"
    case .splitRight: "Split Right"
    case .splitDown: "Split Down"
    case .tab: "New Tab"
    }
  }

  var actionID: ActionID {
    switch self {
    case .pane: "terminal.dock_floating_pane_as_pane"
    case .splitRight: "terminal.dock_floating_pane_right"
    case .splitDown: "terminal.dock_floating_pane_down"
    case .tab: "terminal.dock_floating_pane_as_tab"
    }
  }

  var actionTitle: String {
    switch self {
    case .pane: "Dock Floating Pane as New Pane"
    case .splitRight: "Dock Floating Pane to the Right"
    case .splitDown: "Dock Floating Pane Below"
    case .tab: "Dock Floating Pane as New Tab"
    }
  }

  /// The action that opens a new pane in the same place. In the floating pane its key docks there.
  var openingActionID: ActionID {
    switch self {
    case .pane: "terminal.new_pane"
    case .splitRight: "pane.split_right"
    case .splitDown: "pane.split_down"
    case .tab: "workspace_tab.create"
    }
  }
}

public struct FloatingPaneActionHandlers: Sendable {
  public let canOpen: @Sendable () -> Bool
  public let open: @Sendable (_ program: String?) -> Void
  public let canDock: @Sendable () -> Bool
  public let showDockMenu: @Sendable () -> Void
  public let dock: @Sendable (FloatingPaneDock) -> Void

  public init(
    canOpen: @escaping @Sendable () -> Bool, open: @escaping @Sendable (String?) -> Void,
    canDock: @escaping @Sendable () -> Bool, showDockMenu: @escaping @Sendable () -> Void,
    dock: @escaping @Sendable (FloatingPaneDock) -> Void
  ) {
    self.canOpen = canOpen
    self.open = open
    self.canDock = canDock
    self.showDockMenu = showDockMenu
    self.dock = dock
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
  public let checkForUpdates: (@Sendable () -> ActionDispatchResult)?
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
    floatingPane: FloatingPaneActionHandlers? = nil,
    checkForUpdates: (@Sendable () -> ActionDispatchResult)? = nil
  ) {
    self.openSettings = openSettings
    self.editPrograms = editPrograms
    self.panePopup = panePopup
    self.floatingPane = floatingPane
    self.checkForUpdates = checkForUpdates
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
