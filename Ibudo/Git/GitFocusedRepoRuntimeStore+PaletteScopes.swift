import IbudoCommands

@MainActor
extension GitFocusedRepoRuntimeStore {
  /// A palette scope opened (or closed, with nil). Scopes that show history targets make them
  /// valid for the current model and load the slices the History tab would.
  func paletteScopeChanged(_ load: PaletteScopeLoad?, context: ActionContextSnapshot) {
    let current = currentActionModel(context: context)
    for model in models.values {
      model.setHistoryPresentedByPalette(load == .gitHistory && model === current)
    }
    if load == .gitHistory { current?.loadHistoryForPalette() }
  }
}
