import Foundation
import IbudoCore

public enum ActionContextDeriver {
  public static func activeContexts(for context: ActionContextSnapshot) -> [ActionContext] {
    var contexts: [ActionContext] = []
    if context.keyboardOwnerPane?.kind == .browser {
      contexts.append(.browserPane)
    } else {
      appendPaneContext(from: context.selectedOrCurrentPane?.kind, to: &contexts)
    }
    appendPanelContext(from: context.activePanelMode, to: &contexts)
    if context.workspaceTab != nil {
      contexts.append(.workspaceTab)
    }
    contexts.append(.workspace)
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
    case .changes:
      contexts.append(.changesPane)
    case .browser, .capturedPanel, nil:
      break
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
