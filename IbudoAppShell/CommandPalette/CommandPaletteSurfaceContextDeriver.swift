import IbudoCommands

public enum CommandPaletteSurfaceContextDeriver {
  public static func activeContexts(
    capturedOwner: FocusTransitionOwner?,
    context: ActionContextSnapshot
  ) -> [ActionContext] {
    switch capturedOwner {
    case .some(.composer):
      return [.composer, .workspaceTab, .workspace]
    case .some(.terminal), .some(.pane), .some(.commandPalette), nil:
      return ActionContextDeriver.activeContexts(for: context)
    case .some(.nativeTextInput), .some(.modal), .some(.none):
      return workspaceContexts(for: context)
    }
  }

  private static func workspaceContexts(for context: ActionContextSnapshot) -> [ActionContext] {
    if context.workspaceTab != nil {
      return [.workspaceTab, .workspace]
    }
    return [.workspace]
  }
}
