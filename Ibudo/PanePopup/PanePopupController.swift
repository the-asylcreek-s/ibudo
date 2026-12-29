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
    let bootstrap: TerminalRuntimeBootstrap
    let layoutChanges: LayoutChangeSignal
    let graph: ForwardedWorkspaceGraph?

    func contains(_ paneID: PaneContentID) -> Bool {
      store.workspace(containingPaneContentID: paneID) != nil
    }

    /// A view that reads the pane here redraws when it changes, also in a workspace not on screen.
    func record(of paneID: PaneContentID) -> PaneContentRecord? {
      guard let owner = store.workspace(containingPaneContentID: paneID) else { return nil }
      _ = owner.tabStore.tabChanges.count
      return owner.tabStore.tabs.lazy.flatMap(\.paneContents).first { $0.id == paneID }
    }
  }

  private struct Popup {
    let paneID: PaneContentID
    let home: Home
    let watch: Task<Void, Never>
  }

  private unowned let runtime: IbudoRuntime
  private var popup: Popup?
  private let screen = PanePopupScreen()
  private var screenReads: Task<Void, Never>?

  private(set) lazy var panel: PanePopupPanel = {
    let screen = NSScreen.main?.visibleFrame ?? .zero
    let panel = PanePopupPanel(
      contentRect: NSRect(x: screen.maxX - 348, y: screen.minY + 18, width: 330, height: 196))
    // A saved frame replaces the bottom right corner above.
    panel.setFrameUsingName("PanePopup")
    panel.setFrameAutosaveName("PanePopup")
    return panel
  }()

  /// What shows while the popup is minimised. The popup's own window waits out of view at its size,
  /// so its program does not redraw.
  private(set) lazy var row = PanePopupPanel(contentRect: .zero, isRow: true)

  init(runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  var paneID: PaneContentID? { popup?.paneID }

  var isMinimised: Bool { row.isVisible }

  var pane: PaneContentRecord? {
    popup.flatMap { $0.home.record(of: $0.paneID) }
  }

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
    focusMainWindowPane()
  }

  func toggleMinimised() {
    if isMinimised { reopen() } else { minimise() }
  }

  func minimise() {
    guard popup != nil, !isMinimised else { return }
    let hadKeyboard = panel.isKeyWindow
    screen.latest = nil
    row.setFrame(
      PanePopupRow.frame(from: panel.frame, in: panel.visibleScreenFrame), display: false)
    row.setContent(NSHostingView(rootView: rowContent))
    row.orderFrontRegardless()
    panel.contentView?.isHidden = true
    // Hands the keyboard back to the window or app that had it.
    panel.orderOut(nil)
    screenReads = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        self?.readScreen()
        try? await Task.sleep(for: .seconds(1))
      }
    }
    guard hadKeyboard, NSApp.isActive else { return }
    let window = runtime.terminalRuntimeRegistry.mainWindow
    if window?.isVisible == true { window?.makeKey() }
    focusMainWindowPane()
  }

  func reopen() {
    guard let popup, isMinimised else { return }
    panel.setFrame(
      PanePopupRow.openFrame(
        fromRow: row.frame, size: panel.frame.size, in: row.visibleScreenFrame), display: false)
    panel.contentView?.isHidden = false
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(popup.home.registry.hostView(for: popup.paneID))
    removeRow()
  }

  private func removeRow() {
    screenReads?.cancel()
    row.orderOut(nil)
    row.contentView = nil
  }

  private func focusMainWindowPane() {
    // An open palette keeps the keyboard.
    guard !AppShellRouteContextProvider.isCommandPaletteOpen() else { return }
    runtime.focusActiveWorkspace(in: runtime.terminalRuntimeRegistry.mainWindow)
  }

  private var rowContent: PanePopupRowContent {
    PanePopupRowContent(
      pane: { [weak self] in self?.pane },
      folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
      outage: { [weak self] in
        self?.popup?.home.graph?.servicesAvailable == false ? "Remote server offline." : nil
      },
      screen: screen,
      open: { [weak self] in self?.reopen() },
      putBack: { [weak self] in self?.putBack() },
      putBackAndGo: { [weak self] in self?.putBackAndGo() })
  }

  /// The row shows the terminal's text only while the pane's program has nothing to say itself.
  private func readScreen() {
    guard let popup, PaneStatusStore.shared.attentionItem(for: popup.paneID)?.message == nil
    else { return }
    popup.home.registry.requestScreen(for: popup.paneID) { [weak self] in self?.screen.latest = $0 }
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
        bootstrap: runtime.terminalRuntimeBootstrap, layoutChanges: runtime.layoutChanges,
        graph: nil)
    }
    return Home(
      registry: graph.terminalRuntimeRegistry, store: graph.workspaceStore,
      bootstrap: graph.terminalBootstrap, layoutChanges: graph.layoutChanges, graph: graph)
  }

  private func show(_ paneID: PaneContentID, in home: Home) {
    home.registry.blur(paneID)
    home.registry.cancelPendingFocus()
    home.registry.popup.putBack = { [weak self] in self?.putBack() }
    home.registry.popup.show = { [weak self, server = home.graph?.serverID] in
      self?.reveal($0, server: server)
    }
    home.registry.popup.paneID = paneID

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
    panel.setContent(NSHostingView(rootView: content(in: home)))
    // A replaced graph leaves a minimised popup minimised.
    if isMinimised {
      panel.contentView?.isHidden = true
      row.setContent(NSHostingView(rootView: rowContent))
    } else {
      panel.orderFrontRegardless()
    }
  }

  private func content(in home: Home) -> PanePopupContent {
    PanePopupContent(
      pane: { [weak self] in self?.pane },
      folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
      terminal: { pane in
        let terminal = home.bootstrap.popupTerminalView(for: pane)
        return home.graph?.forwardedPane(hasStrip: false) { terminal } ?? terminal
      },
      minimise: { [weak self] in self?.minimise() },
      putBack: { [weak self] in self?.putBack() },
      putBackAndGo: { [weak self] in self?.putBackAndGo() })
  }

  /// Takes the pane out of the popup; its slot shows it again on the next render.
  private func end() {
    guard let popup else { return }
    self.popup = nil
    popup.watch.cancel()
    popup.home.registry.popup.paneID = nil
    removeRow()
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
    GestureFailurePresenter.report(runtime.revealPane(paneID, server: server ?? "local"))
  }
}
