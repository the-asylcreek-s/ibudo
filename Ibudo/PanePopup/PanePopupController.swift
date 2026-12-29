import AppKit
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import SwiftUI

/// Moves terminal panes into popup windows and back. A pane stays in its tab and only its view
/// moves, so nothing restarts.
@MainActor
final class PanePopupController {
  private static let frameName = "PanePopup"

  private unowned let runtime: IbudoRuntime
  /// The one with the keyboard, or else the last one that had it, comes last.
  private(set) var popups: [PanePopup] = []

  init(runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  /// The popup that commands act on.
  var current: PanePopup? { popups.last }

  func hasKeyboard(_ paneID: PaneContentID) -> Bool {
    popup(of: paneID)?.home.registry.popupHasKeyboard(paneID) == true
  }

  var openablePaneID: PaneContentID? {
    guard let tab = runtime.displayedWorkspaceStore?.selectedTabStore.selectedTab,
      let pane = tab.paneContents.first(where: { $0.id == tab.focusState.selectedPaneContentID }),
      pane.kind.isTerminalLike, popup(of: pane.id) == nil
    else { return nil }
    return pane.id
  }

  /// `paneID` is a terminal pane of the server on screen. One already in a popup shows that popup.
  func open(_ paneID: PaneContentID) {
    if let popup = popup(of: paneID) {
      popup.reopen()
      return popup.panel.makeKeyAndOrderFront(nil)
    }
    let popup = PanePopup(
      paneID, in: PaneHome(runtime, graph: runtime.remoteServers.activeGraph), runtime: runtime)
    if let last = popups.last {
      popup.panel.setFrame(frame(beside: last), display: false)
    } else {
      // A saved frame replaces the bottom right corner the window starts in.
      popup.panel.setFrameUsingName(Self.frameName)
      popup.panel.setFrameAutosaveName(Self.frameName)
    }
    popup.panel.becameKey = { [weak self, weak popup] in popup.map { self?.use($0) } }
    popup.ended = { [weak self, weak popup] in self?.popups.removeAll { $0 === popup } }
    popups.append(popup)
    popup.show()
    popup.panel.makeKey()
  }

  /// A server's graph was loaded again or dropped.
  func reconcile() {
    for popup in popups { popup.reconcile() }
  }

  /// Brings ibùdó forward on the pane.
  func reveal(_ paneID: PaneContentID, server: String?) {
    let window = runtime.terminalRuntimeRegistry.mainWindow
    window?.deminiaturize(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
    GestureFailurePresenter.report(runtime.revealPane(paneID, server: server ?? "local"))
  }

  func popup(of paneID: PaneContentID) -> PanePopup? {
    popups.first { $0.paneID == paneID }
  }

  private func use(_ popup: PanePopup) {
    popups.removeAll { $0 === popup }
    popups.append(popup)
  }

  /// Towards the middle of the screen, far enough that minimised rows do not cover each other.
  private func frame(beside last: PanePopup) -> NSRect {
    let screen = last.panel.visibleScreenFrame
    let step = PanePopupRow.size.height + 7
    var frame = last.panel.frame
    let dx = frame.midX < screen.midX ? step : -step
    let dy = frame.midY < screen.midY ? step : -step
    repeat {
      frame = frame.offsetBy(dx: dx, dy: dy)
    } while popups.contains { $0.panel.frame.origin == frame.origin }
    return frame
  }
}

/// One terminal pane in its popup window.
@MainActor
final class PanePopup {
  let paneID: PaneContentID
  private(set) var home: PaneHome
  let panel: PanePopupPanel
  /// What shows while the popup is minimised. The popup's own window waits out of view at its size,
  /// so its program does not redraw.
  let row = PanePopupPanel(contentRect: .zero, isRow: true)
  var ended: () -> Void = {}

  private unowned let runtime: IbudoRuntime
  private let screen = PanePopupScreen()
  private var screenReads: Task<Void, Never>?
  private var watch: Task<Void, Never>?

  init(_ paneID: PaneContentID, in home: PaneHome, runtime: IbudoRuntime) {
    self.paneID = paneID
    self.home = home
    self.runtime = runtime
    let screen = NSScreen.main?.visibleFrame ?? .zero
    panel = PanePopupPanel(
      contentRect: NSRect(x: screen.maxX - 348, y: screen.minY + 18, width: 330, height: 196))
    panel.sendKey = { [weak self] key in
      _ = self?.home.registry.sendKey(key, to: paneID)
    }
  }

  var isMinimised: Bool { row.isVisible }

  var pane: PaneContentRecord? { home.record(of: paneID) }

  func putBack() {
    if panel.isKeyWindow, NSApp.isActive { makeMainWindowKey() }
    end()
    runtime.focusMainWindowPane()
  }

  func putBackAndGo() {
    end()
    runtime.panePopup.reveal(paneID, server: home.graph?.serverID)
  }

  func toggleMinimised() {
    if isMinimised { reopen() } else { minimise() }
  }

  func minimise() {
    guard !isMinimised else { return }
    let givesKeyboardBack = panel.isKeyWindow && NSApp.isActive
    screen.latest = nil
    row.setFrame(
      PanePopupRow.frame(from: panel.frame, in: panel.visibleScreenFrame), display: false)
    row.setContent(NSHostingView(rootView: rowContent))
    row.orderFrontRegardless()
    if givesKeyboardBack { makeMainWindowKey() }
    panel.contentView?.isHidden = true
    // Hands the keyboard back to the app that had it.
    panel.orderOut(nil)
    screenReads = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        self?.readScreen()
        try? await Task.sleep(for: .seconds(1))
      }
    }
    if givesKeyboardBack { runtime.focusMainWindowPane() }
  }

  func reopen() {
    guard isMinimised else { return }
    panel.setFrame(
      PanePopupRow.openFrame(
        fromRow: row.frame, size: panel.frame.size, in: row.visibleScreenFrame), display: false)
    panel.contentView?.isHidden = false
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(home.registry.hostView(for: paneID))
    removeRow()
  }

  /// Before the popup's window hides, or another popup gets the keyboard and counts as used last.
  private func makeMainWindowKey() {
    let window = runtime.terminalRuntimeRegistry.mainWindow
    if window?.isVisible == true { window?.makeKey() }
  }

  private func removeRow() {
    screenReads?.cancel()
    row.orderOut(nil)
    row.contentView = nil
  }

  private var rowContent: PanePopupRowContent {
    PanePopupRowContent(
      pane: { [weak self] in self?.pane },
      folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
      outage: { [weak self] in
        self?.home.graph?.servicesAvailable == false ? "Remote server offline." : nil
      },
      screen: screen,
      open: { [weak self] in self?.reopen() },
      putBack: { [weak self] in self?.putBack() },
      putBackAndGo: { [weak self] in self?.putBackAndGo() })
  }

  /// The row shows the terminal's text only while the pane's program has nothing to say itself.
  private func readScreen() {
    guard PaneStatusStore.shared.attentionItem(for: paneID)?.message == nil else { return }
    home.registry.requestScreen(for: paneID) { [weak self] in self?.screen.latest = $0 }
  }

  /// The pane's graph may have been loaded again or dropped.
  func reconcile() {
    guard let previous = home.graph else { return }
    let graph = runtime.remoteServers.graph(for: previous.serverID)
    guard graph !== previous else { return }
    let home = PaneHome(runtime, graph: graph)
    guard graph != nil, home.contains(paneID) else { return end() }
    previous.terminalRuntimeRegistry.popup.paneIDs.remove(paneID)
    self.home = home
    show()
    // The new graph may not view an SSH pane in a workspace it does not show.
    if let pane { home.bootstrap.managedSSHRuntime?.prepare(pane) }
  }

  func show() {
    let registry = home.registry
    registry.blur(paneID)
    registry.cancelPendingFocus()
    // Every popup of this registry shares these, so they must outlive this one.
    registry.popup.putBack = { [weak runtime] in runtime?.panePopup.popup(of: $0)?.putBack() }
    registry.popup.show = { [weak runtime, server = home.graph?.serverID] in
      runtime?.panePopup.reveal($0, server: server)
    }
    registry.popup.paneIDs.insert(paneID)

    watch?.cancel()
    watch = Task { @MainActor [weak self, home, paneID] in
      while !Task.isCancelled {
        if await home.layoutChanges.wait(
          timeout: .seconds(3600), until: { !home.contains(paneID) })
        {
          self?.end()
          return
        }
      }
    }
    panel.holdsSSH = pane?.kind == .sshTerminal
    panel.setContent(NSHostingView(rootView: content))
    // A replaced graph leaves a minimised popup minimised.
    if isMinimised {
      panel.contentView?.isHidden = true
      row.setContent(NSHostingView(rootView: rowContent))
    } else {
      panel.orderFrontRegardless()
    }
  }

  private var content: PanePopupContent {
    PanePopupContent(
      pane: { [weak self] in self?.pane },
      folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
      terminal: { [home] in home.terminalView(for: $0) },
      minimise: { [weak self] in self?.minimise() },
      putBack: { [weak self] in self?.putBack() },
      putBackAndGo: { [weak self] in self?.putBackAndGo() })
  }

  /// Takes the pane out of the popup; its slot shows it again on the next render.
  private func end() {
    ended()
    watch?.cancel()
    home.registry.popup.paneIDs.remove(paneID)
    removeRow()
    panel.setFrameAutosaveName("")
    panel.orderOut(nil)
    panel.contentView = nil
    home.graph?.refreshManagedSSHViewers()
  }
}
