import Foundation
import IbudoCore

public enum ActionContextDeriver {
  public static func activeContexts(for context: ActionContextSnapshot) -> [ActionContext] {
    var contexts: [ActionContext] = []
    // Same target rule as pane action dispatch: the keyboard owner first, else the selected pane.
    let paneKind = (context.keyboardOwnerPane ?? context.selectedOrCurrentPane)?.kind
    appendPaneContext(from: paneKind, to: &contexts)
    if context.panelHasKeyboard {
      appendPanelContext(from: context.activePanelMode, to: &contexts)
    }
    if context.workspaceTab != nil {
      contexts.append(.workspaceTab)
    }
    contexts.append(.workspace)
    return contexts
  }

  /// Palette-only: the shown panel's actions are offered wherever the keyboard is, and git and
  /// GitHub actions wherever the focused pane is in a repo. Keymap routing keeps using
  /// `activeContexts`, so panel bindings need the keyboard in the panel.
  public static func paletteContexts(for context: ActionContextSnapshot) -> [ActionContext] {
    var shown = context
    shown.panelHasKeyboard = true
    var contexts = activeContexts(for: shown)
    if context.repo != nil, !contexts.contains(.gitPanel) {
      contexts.append(.gitPanel)
    }
    return contexts
  }

  private static func appendPaneContext(
    from paneKind: PaneKind?, to contexts: inout [ActionContext]
  ) {
    switch paneKind {
    case .terminal:
      contexts.append(.terminalPane)
    case .sshTerminal:
      contexts.append(.sshPane)
      contexts.append(.terminalPane)
    case .filePreview:
      contexts.append(.filePreviewPane)
    case .diff:
      contexts.append(.diffPane)
    case .browser:
      contexts.append(.browserPane)
    case .capturedPanel, nil:
      break
    }
    if paneKind != nil {
      contexts.append(.pane)
    }
  }

  private static func appendPanelContext(
    from panelMode: PanelModeID?, to contexts: inout [ActionContext]
  ) {
    switch panelMode {
    case .git:
      contexts.append(.gitPanel)
    case .files:
      contexts.append(.fileTreePanel)
    case .snippets:
      contexts.append(.snippetsPanel)
    case .ssh, .ports, .activity, nil:
      break
    }
  }
}
