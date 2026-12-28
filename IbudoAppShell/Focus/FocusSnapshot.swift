import AppKit
import IbudoCommands
import IbudoCore

public enum FocusTransitionOwner: String, Sendable {
  case commandPalette = "command_palette"
  case composer
  case nativeTextInput = "native_text_input"
  case terminal
  case pane
  case panel
  case modal
  case none
}

public enum FocusTransitionReason: String, Sendable {
  case commandPaletteOpened = "command_palette_opened"
  case commandPaletteClosed = "command_palette_closed"
  case commandPaletteActionCompleted = "command_palette_action_completed"
  case composerAction = "composer_action"
  case paneFocusAction = "pane_focus_action"
  case bonsplitUserFocus = "bonsplit_user_focus"
  case rightSidebarClosed = "right_sidebar_closed"
  case routeContext = "route_context"
  case sessionRestore = "session_restore"
  case sheetDismissed = "sheet_dismissed"
}

public struct FocusRestorationHandle: Sendable, Equatable {
  public let capturedOwner: FocusTransitionOwner
  let id: Int

  init(id: Int, capturedOwner: FocusTransitionOwner) {
    self.id = id
    self.capturedOwner = capturedOwner
  }
}

protocol PaneOwnedTextInputResponder: AnyObject {}
public protocol BrowserOwnedTextInputResponder: AnyObject {}
protocol ComposerOwnedTextInputResponder: AnyObject {}
/// The view that holds the side panels.
protocol PanelKeyboardHost: AnyObject {}

@MainActor
public final class FocusSnapshot {
  public let windowID: String?
  public private(set) weak var window: NSWindow?
  public let capturedOwner: FocusTransitionOwner
  public let actionContext: ActionContextSnapshot
  public let keyboardOwnerPane: PaneActionContext?
  public let lastTerminalLikePaneID: PaneContentID?
  public let terminalRuntimeFocusedPaneID: PaneContentID?
  public private(set) weak var firstResponder: NSResponder?
  public let firstResponderClassName: String?
  public let firstResponderIsTextInput: Bool
  public let firstResponderIsNativeTextInput: Bool
  public let firstResponderHasMarkedText: Bool
  public let modalActive: Bool

  init(
    window: NSWindow?,
    windowID: String?,
    capturedOwner: FocusTransitionOwner,
    actionContext: ActionContextSnapshot,
    terminalRuntimeFocusedPaneID: PaneContentID?,
    firstResponder: NSResponder?,
    textInputRestoreTarget: NSResponder? = nil,
    firstResponderIsNativeTextInput: Bool,
    firstResponderIsPaneOwnedTextInput: Bool = false,
    firstResponderHasMarkedText: Bool,
    modalActive: Bool
  ) {
    self.window = window
    self.windowID = windowID
    self.capturedOwner = capturedOwner
    self.actionContext = actionContext
    switch capturedOwner {
    case .terminal, .pane:
      self.keyboardOwnerPane = actionContext.keyboardOwnerPane
    case .commandPalette, .composer, .nativeTextInput, .panel, .modal, .none:
      self.keyboardOwnerPane = nil
    }
    self.lastTerminalLikePaneID = actionContext.lastTerminalLikePane?.id
    self.terminalRuntimeFocusedPaneID = terminalRuntimeFocusedPaneID
    self.firstResponder =
      firstResponderIsNativeTextInput || firstResponderIsPaneOwnedTextInput
        || capturedOwner == .composer || capturedOwner == .panel
      ? textInputRestoreTarget ?? firstResponder
      : nil
    self.firstResponderClassName = firstResponder.map { String(describing: type(of: $0)) }
    self.firstResponderIsTextInput = firstResponder is NSTextInputClient
    self.firstResponderIsNativeTextInput = firstResponderIsNativeTextInput
    self.firstResponderHasMarkedText = firstResponderHasMarkedText
    self.modalActive = modalActive
  }
}
