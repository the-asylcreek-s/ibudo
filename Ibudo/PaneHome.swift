import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import SwiftUI

/// Where a pane shown in its own window lives: this Mac, or one forwarded graph.
@MainActor
struct PaneHome {
  let registry: TerminalRuntimeRegistry
  let store: WorkspaceStore
  let bootstrap: TerminalRuntimeBootstrap
  let layoutChanges: LayoutChangeSignal
  let graph: ForwardedWorkspaceGraph?

  init(_ runtime: IbudoRuntime, graph: ForwardedWorkspaceGraph?) {
    self.graph = graph
    registry = graph?.terminalRuntimeRegistry ?? runtime.terminalRuntimeRegistry
    store = graph?.workspaceStore ?? runtime.workspaceStore
    bootstrap = graph?.terminalBootstrap ?? runtime.terminalRuntimeBootstrap
    layoutChanges = graph?.layoutChanges ?? runtime.layoutChanges
  }

  func contains(_ paneID: PaneContentID) -> Bool {
    store.workspace(containingPaneContentID: paneID) != nil
  }

  /// A view that reads the pane here redraws when it changes, also in a workspace not on screen.
  func record(of paneID: PaneContentID) -> PaneContentRecord? {
    guard let owner = store.workspace(containingPaneContentID: paneID) else { return nil }
    _ = owner.tabStore.tabChanges.count
    return owner.tabStore.tabs.lazy.flatMap(\.paneContents).first { $0.id == paneID }
  }

  func terminalView(for pane: PaneContentRecord) -> AnyView {
    let terminal = bootstrap.ownWindowTerminalView(for: pane)
    return graph?.forwardedPane(hasStrip: false) { terminal } ?? terminal
  }
}

extension IbudoRuntime {
  /// Gives the keyboard back to the main window's pane. An open palette keeps it.
  func focusMainWindowPane() {
    guard !AppShellRouteContextProvider.isCommandPaletteOpen() else { return }
    focusActiveWorkspace(in: terminalRuntimeRegistry.mainWindow)
  }
}
