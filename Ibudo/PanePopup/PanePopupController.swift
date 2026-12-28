import AppKit
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import SwiftUI

/// Moves one terminal pane into the popup window and back. The pane stays in its tab and only its
/// view moves, so nothing restarts.
@MainActor
final class PanePopupController {
  /// Where the popup's pane lives: this Mac, or one forwarded graph.
  @MainActor
  private struct Home {
    let registry: TerminalRuntimeRegistry
    let store: WorkspaceStore
    let surfaces: BonsplitWorkspaceTabSurfaceRegistry
    let bootstrap: TerminalRuntimeBootstrap
    let layoutChanges: LayoutChangeSignal
    let graph: ForwardedWorkspaceGraph?

    func contains(_ paneID: PaneContentID) -> Bool {
      store.workspace(containingPaneContentID: paneID) != nil
    }

    func record(of paneID: PaneContentID) -> PaneContentRecord? {
      let lookup = TerminalLinkOpener.store(store)
      guard let tabID = lookup.pane(paneID)?.tabID else { return nil }
      // Only the tab's surface tells a view about a change.
      return surfaces.surface(for: tabID)?.paneContent(for: paneID) ?? lookup.record(paneID, tabID)
    }
  }

  private struct Popup {
    let paneID: PaneContentID
    let home: Home
    let watch: Task<Void, Never>
  }

  private unowned let runtime: IbudoRuntime
  private var popup: Popup?

  private(set) lazy var panel: PanePopupPanel = {
    let screen = NSScreen.main?.visibleFrame ?? .zero
    let panel = PanePopupPanel(
      contentRect: NSRect(x: screen.maxX - 348, y: screen.minY + 18, width: 330, height: 196))
    // A saved frame replaces the bottom right corner above.
    panel.setFrameUsingName("PanePopup")
    panel.setFrameAutosaveName("PanePopup")
    return panel
  }()

  init(runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  var paneID: PaneContentID? { popup?.paneID }

  func hasKeyboard(_ paneID: PaneContentID) -> Bool {
    popup?.home.registry.popupHasKeyboard(paneID) == true
  }

  var openablePaneID: PaneContentID? {
    guard let pane = runtime.activeActionContext(focusedWindowID: "main-window").selectedPane,
      pane.kind.isTerminalLike, pane.id != paneID
    else { return nil }
    return pane.id
  }

  /// `paneID` is a terminal pane of the server on screen.
  func open(_ paneID: PaneContentID) {
    putBack()
    show(paneID, in: home(of: runtime.remoteServers.activeGraph))
    panel.makeKey()
  }

  func putBack() {
    guard popup != nil else { return }
    end()
    runtime.focusActiveWorkspace(in: runtime.terminalRuntimeRegistry.mainWindow)
  }

  func putBackAndGo() {
    guard let popup else { return }
    end()
    reveal(popup.paneID, server: popup.home.graph?.serverID)
  }

  /// A server's graph was loaded again or dropped.
  func reconcile() {
    guard let popup, let previous = popup.home.graph else { return }
    let graph = runtime.remoteServers.graph(for: previous.serverID)
    guard graph !== previous else { return }
    guard let graph, home(of: graph).contains(popup.paneID) else { return end() }
    popup.watch.cancel()
    previous.terminalRuntimeRegistry.popup.paneID = nil
    let home = home(of: graph)
    show(popup.paneID, in: home)
    // The new graph may not view an SSH pane in a workspace it does not show.
    if let pane = home.record(of: popup.paneID) { home.bootstrap.managedSSHRuntime?.prepare(pane) }
  }

  private func home(of graph: ForwardedWorkspaceGraph?) -> Home {
    guard let graph else {
      return Home(
        registry: runtime.terminalRuntimeRegistry, store: runtime.workspaceStore,
        surfaces: runtime.bonsplitWorkspaceTabSurfaceRegistry,
        bootstrap: runtime.terminalRuntimeBootstrap, layoutChanges: runtime.layoutChanges,
        graph: nil)
    }
    return Home(
      registry: graph.terminalRuntimeRegistry, store: graph.workspaceStore,
      surfaces: graph.surfaceRegistry, bootstrap: graph.terminalBootstrap,
      layoutChanges: graph.layoutChanges, graph: graph)
  }

  private func show(_ paneID: PaneContentID, in home: Home) {
    home.registry.blur(paneID)
    home.registry.cancelPendingFocus()
    home.registry.popup.putBack = { [weak self] in self?.putBack() }
    home.registry.popup.show = { [weak self, server = home.graph?.serverID] in
      self?.reveal($0, server: server)
    }
    home.registry.popup.paneID = paneID

    let content = NSHostingView(rootView: content(paneID, in: home))
    // The window's size is the user's, not the content's.
    content.sizingOptions = []
    panel.contentView = content
    content.layoutSubtreeIfNeeded()
    panel.orderFrontRegardless()

    let watch = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        if await home.layoutChanges.wait(
          timeout: .seconds(3600), until: { !home.contains(paneID) })
        {
          self?.end()
          return
        }
      }
    }
    popup = Popup(paneID: paneID, home: home, watch: watch)
  }

  private func content(_ paneID: PaneContentID, in home: Home) -> PanePopupContent {
    PanePopupContent(
      pane: { home.record(of: paneID) },
      folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
      terminal: { pane in
        let terminal = home.bootstrap.popupTerminalView(for: pane)
        return home.graph?.forwardedPane(hasStrip: false) { terminal } ?? terminal
      },
      putBack: { [weak self] in self?.putBack() },
      putBackAndGo: { [weak self] in self?.putBackAndGo() })
  }

  /// Takes the pane out of the popup; its slot shows it again on the next render.
  private func end() {
    guard let popup else { return }
    self.popup = nil
    popup.watch.cancel()
    popup.home.registry.popup.paneID = nil
    panel.orderOut(nil)
    panel.contentView = nil
    popup.home.graph?.refreshManagedSSHViewers()
  }

  /// Brings ibùdó forward on the pane.
  private func reveal(_ paneID: PaneContentID, server: String?) {
    let window = runtime.terminalRuntimeRegistry.mainWindow
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
    runtime.revealPane(paneID, server: server ?? "local")
  }
}
