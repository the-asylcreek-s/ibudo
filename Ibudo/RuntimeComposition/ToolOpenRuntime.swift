import IbudoCore

/// The pane an app-local Neovim open came from: the preview opens in its split.
@MainActor
enum ToolOpenRuntime {
  @TaskLocal static var sourcePaneID: PaneContentID?
}
