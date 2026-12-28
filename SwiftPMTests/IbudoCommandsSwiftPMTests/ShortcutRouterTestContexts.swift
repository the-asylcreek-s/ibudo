import IbudoCommands
import IbudoCore

extension ShortcutRouteContext {
  static let workspaceOnly = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )

  static let nativeInputFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let nativeInputAndTerminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let nativeInputFocusedWithSelectedTerminalPane = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let nativeInputFocusedWithSelectedFilePreviewPane = ShortcutRouteContext(
    activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let filePreviewPaneFocused = ShortcutRouteContext(
    activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
    paneKeyboardFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let browserPaneFocused = ShortcutRouteContext(
    activeContexts: [.browserPane, .workspaceTab, .workspace],
    paneKeyboardFocused: true,
    actionContext: ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
      keyboardOwnerPane: PaneActionContext(
        id: "browser-1", index: 0, kind: .browser, title: "Browser"))
  )

  static let markedTextInTerminal = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    firstResponderHasMarkedText: true,
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let modalOpen = ShortcutRouteContext(
    activeContexts: [.workspace],
    modalState: .active,
    actionContext: ActionContextSnapshot()
  )

  static let modalNativeInputFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    modalState: .active,
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let paletteOpen = ShortcutRouteContext(
    activeContexts: [.commandPalette, .workspace],
    commandPaletteOpen: true,
    actionContext: ActionContextSnapshot()
  )

  static let paletteOpenInputFocused = ShortcutRouteContext(
    activeContexts: [.commandPalette, .workspace],
    commandPaletteOpen: true,
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let shortcutRecorderActive = ShortcutRouteContext(
    activeContexts: [.workspace],
    shortcutRecorderActive: true,
    actionContext: ActionContextSnapshot()
  )

  static let composerFocused = ShortcutRouteContext(
    activeContexts: [.composer, .gitPanel, .workspaceTab, .workspace],
    composerFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let leaderWorkspace = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )

  static let leaderTerminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let terminalWithoutLeaderBinding = ShortcutRouteContext(
    activeContexts: [.terminalPane],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let sshFocused = ShortcutRouteContext(
    activeContexts: [.sshPane, .terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )
}
