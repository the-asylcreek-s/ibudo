import IbudoCommands

public enum CommandPaletteSurfaceContextDeriver {
  public static func activeContexts(
    capturedOwner: FocusTransitionOwner?,
    context: ActionContextSnapshot
  ) -> [ActionContext] {
    switch capturedOwner {
    case .some(.composer):
      return [.composer] + ActionContextDeriver.paletteContexts(for: context)
    case .some(.terminal), .some(.pane), .some(.commandPalette), .some(.nativeTextInput),
      .some(.panel), .some(.none), nil:
      return ActionContextDeriver.paletteContexts(for: context)
    case .some(.modal):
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
