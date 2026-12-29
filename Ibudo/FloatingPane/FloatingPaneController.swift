import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Opens the floating pane, a new terminal in its own tab that the window shows over everything, and
/// closes or docks it.
@MainActor
@Observable
final class FloatingPaneController {
  private struct Floating {
    let paneID: PaneContentID
    let tabID: WorkspaceTabID
    let tabs: WorkspaceTabStore
    let home: PaneHome
    let watch: Task<Void, Never>
  }

  @ObservationIgnored private unowned let runtime: IbudoRuntime
  private var floating: Floating?
  @ObservationIgnored private var isOpening = false
  /// A close or a dock is on its way to the server.
  @ObservationIgnored private var isEnding = false
  @ObservationIgnored private var isDocking = false
  @ObservationIgnored private let dockAnchor = IbudoMenuAnchor()
  @ObservationIgnored private(set) var panel: FloatingPanePanel?
  @ObservationIgnored var confirmClose: @MainActor (ActionConfirmationPrompt) -> Bool =
    RuntimeLaunchBootstrap.confirmAction
  @ObservationIgnored var confirmQuit: @MainActor (String) -> Bool = ApplicationQuitConfirmation
    .confirm(message:)
  @ObservationIgnored var quitCloseLimit: Duration = .seconds(3)

  init(runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  var paneID: PaneContentID? { floating?.paneID }

  var canOpen: Bool { floating == nil && !isOpening }

  /// Lasts until a docked pane is shown. The pane behind has the keyboard for a moment before that,
  /// which must not count as the user seeing it.
  var coversWindow: Bool { floating != nil || isDocking }

  private var pane: PaneContentRecord? {
    floating.flatMap { $0.home.record(of: $0.paneID) }
  }

  func open(program: String? = nil) {
    guard canOpen else { return }
    guard runtime.displayedWorkspaceStore != nil else {
      return GestureFailurePresenter.afterReturn {
        GestureFailurePresenter.report("session_unavailable")
      }
    }
    let home = PaneHome(runtime, graph: runtime.remoteServers.activeGraph)
    let workspaceID = home.store.selectedWorkspaceID
    let tabs = home.store.selectedTabStore
    guard let tab = tabs.selectedTab,
      let source = tab.focusState.lastFocusedTerminalLikePaneContentID ?? tab.paneContents.first?.id
    else { return }
    let tabID = WorkspaceTabID(UUID().uuidString)
    // The mark goes on before the command, so the tab never shows in the strip.
    tabs.floatingTabID = tabID
    isOpening = true
    Task { @MainActor in
      defer { isOpening = false }
      let creator = SessionCreator(
        sender: { SessionCreator.sender(for: self.commands(of: home)) }, store: { home.store },
        layoutChanges: home.layoutChanges)
      let result = await creator.createTab(
        from: source, in: workspaceID, program: program, tabID: tabID.rawValue,
        actionID: "terminal.new_floating_pane"
      ) { _ in }
      guard case .succeeded = result,
        let paneID = tabs.tabs.first(where: { $0.id == tabID })?.paneContents.first?.id
      else {
        tabs.floatingTabID = nil
        // The palette leaves the keyboard to the floating pane, so nothing has it now.
        runtime.focusMainWindowPane()
        if case .unavailable(let refusal) = result {
          GestureFailurePresenter.afterReturn {
            GestureFailurePresenter.report(refusal.diagnosticCode)
          }
        }
        return
      }
      show(paneID, tabID: tabID, tabs: tabs, in: home)
    }
  }

  /// Closes the pane and its tab, asking first when something is still running.
  func close() {
    guard let floating, !isEnding else { return }
    isEnding = true
    Task { @MainActor in
      defer { isEnding = false }
      let closer = closer(for: floating.home)
      var result = await closer.close(
        pane: floating.paneID, in: floating.tabID, confirmation: .none)
      if case .requiresConfirmation(let prompt) = result {
        guard confirmClose(prompt) else { return }
        result = await closer.close(
          pane: floating.paneID, in: floating.tabID, confirmation: .confirmed(prompt.id))
      }
      GestureFailurePresenter.reportAfterReturn(result)
    }
  }

  var dockItems: [IbudoMenuItem] {
    FloatingPaneDock.allCases.map { place in
      .action(title: place.title) { [weak self] in self?.dock(place) }
    }
  }

  func showDockMenu() {
    // The menu's run loop must not start inside a key event or a main queue block, which would
    // hold back everything else queued for the main thread.
    RunLoop.main.perform {
      MainActor.assumeIsolated { self.dockAnchor.open(self.dockItems) }
    }
  }

  /// Makes the pane an ordinary one, next to the pane focused behind it or in its own tab. The
  /// program keeps running.
  func dock(_ place: FloatingPaneDock) {
    guard let floating, !isEnding else { return }
    let placement: PaneCreatePlacement
    switch place {
    case .pane: placement = .sameSlot
    case .splitRight: placement = .splitRight
    case .splitDown: placement = .splitBelow
    case .tab:
      isDocking = true
      defer { isDocking = false }
      makeOrdinary()
      return reveal(floating.paneID, in: floating.home)
    }
    guard let behind = floating.tabs.selectedTab, let target = focusedPane(in: behind) else {
      return
    }
    guard let commands = commands(of: floating.home) else {
      return GestureFailurePresenter.report("session_unavailable")
    }
    isEnding = true
    isDocking = true
    Task { @MainActor in
      defer {
        isEnding = false
        isDocking = false
      }
      do {
        try await commands.movePaneToTab(
          paneID: floating.paneID.rawValue, targetPaneID: target.rawValue, placement: placement)
      } catch {
        return GestureFailurePresenter.report(error, "The pane could not be docked.")
      }
      guard await arrival(of: floating.paneID, in: behind.id, of: floating) else { return }
      // The emptied tab going may have ended the floating state already.
      if self.floating?.paneID == floating.paneID { end() }
      reveal(floating.paneID, in: floating.home)
    }
  }

  private func focusedPane(in tab: WorkspaceTabRecord) -> PaneContentID? {
    tab.focusState.selectedPaneContentID ?? tab.paneContents.first?.id
  }

  private func arrival(
    of paneID: PaneContentID, in tabID: WorkspaceTabID, of floating: Floating
  ) async -> Bool {
    await floating.home.layoutChanges.wait(timeout: .seconds(3)) {
      floating.tabs.tabs.contains { tab in
        tab.id == tabID && tab.paneContents.contains { $0.id == paneID }
      }
    }
  }

  private func reveal(_ paneID: PaneContentID, in home: PaneHome) {
    runtime.revealPane(paneID, server: home.graph?.serverID ?? "local")
  }

  private func makeOrdinary() {
    guard let floating else { return }
    floating.tabs.floatingTabID = nil
    if let graph = floating.home.graph {
      graph.refreshProjection()
    } else {
      runtime.refreshActionContextProjection()
    }
    end()
  }

  /// Closes the pane before the app quits, so it is not left behind as a tab. Nil when the user
  /// keeps the app open, else whether the user was asked. A close that fails does not stop the quit.
  func closeForQuit() async -> Bool? {
    guard let floating else { return false }
    let result = await closeWithinLimit(floating, confirmation: .none)
    guard case .requiresConfirmation(let prompt) = result else { return false }
    let name = pane?.effectiveTitle ?? "A program"
    guard confirmQuit("\(name) is still running in the floating pane. Quitting ends it.") else {
      return nil
    }
    _ = await closeWithinLimit(floating, confirmation: .confirmed(prompt.id))
    return true
  }

  /// A server that just became unreachable must not hold up the quit.
  private func closeWithinLimit(
    _ floating: Floating, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let close = Task {
      await closer(for: floating.home).close(
        pane: floating.paneID, in: floating.tabID, confirmation: confirmation)
    }
    let limit = Task {
      try await Task.sleep(for: quitCloseLimit)
      close.cancel()
    }
    defer { limit.cancel() }
    return await close.value
  }

  /// A server's graph was loaded again or dropped.
  func reconcile() {
    guard let previous = floating, let old = previous.home.graph else { return }
    let graph = runtime.remoteServers.graph(for: old.serverID)
    guard graph !== old else { return }
    guard let graph,
      let tabs = graph.workspaceStore.workspace(containingTabID: previous.tabID)?.tabStore
    else { return end() }
    previous.watch.cancel()
    old.terminalRuntimeRegistry.floatingPaneID = nil
    if tabs.selectedTabID == previous.tabID,
      let other = tabs.tabs.first(where: { $0.id != previous.tabID })
    {
      _ = tabs.selectTab(other.id)
    }
    tabs.floatingTabID = previous.tabID
    show(
      previous.paneID, tabID: previous.tabID, tabs: tabs, in: PaneHome(runtime, graph: graph))
    graph.refreshProjection()
  }

  private func show(
    _ paneID: PaneContentID, tabID: WorkspaceTabID, tabs: WorkspaceTabStore, in home: PaneHome
  ) {
    home.registry.cancelPendingFocus()
    home.registry.floatingPaneID = paneID
    floating = Floating(
      paneID: paneID, tabID: tabID, tabs: tabs, home: home,
      watch: watch(paneID, tabID: tabID, in: home))
    // Another server may have come on screen while the pane was made.
    home.graph?.refreshManagedSSHViewers()
    let panel = self.panel ?? FloatingPanePanel()
    self.panel = panel
    panel.requestClose = { [weak self] in self?.close() }
    panel.sendKey = { _ = home.registry.sendKey($0, to: paneID) }
    panel.holdsSSH = pane?.kind == .sshTerminal
    if panel.parent == nil, let window = runtime.terminalRuntimeRegistry.mainWindow {
      panel.cover(window)
    }
    panel.setCard(
      FloatingPaneCard(
        pane: { [weak self] in self?.pane },
        folder: { CommandRoutingLaunchBootstrap.ControllerBuilder.paneDetail($0) },
        terminal: { home.terminalView(for: $0) },
        dockAnchor: dockAnchor,
        dockItems: { [weak self] in self?.dockItems ?? [] },
        close: { [weak self] in self?.close() }))
  }

  private func watch(
    _ paneID: PaneContentID, tabID: WorkspaceTabID, in home: PaneHome
  ) -> Task<Void, Never> {
    Task { @MainActor [weak self] in
      let step = {
        home.store.workspace(containingTabID: tabID)?.tabStore.floatingStep(paneID) ?? .gone
      }
      // Each step is acted on once, so a refused command is not sent again and again.
      var handled = FloatingPaneStep.keep
      while !Task.isCancelled {
        guard await home.layoutChanges.wait(timeout: .seconds(3600), until: { step() != handled })
        else { continue }
        var next = step()
        // After a failed move out, what is left without the floating pane is that pane, not a new
        // shell, so the tab stays.
        if case .moveOut = handled, next == .replaced { next = .becomesOrdinary }
        handled = next
        await self?.apply(handled)
      }
    }
  }

  private func apply(_ step: FloatingPaneStep) async {
    guard let floating else { return }
    switch step {
    case .keep: break
    case .gone: end()
    case .becomesOrdinary: makeOrdinary()
    case .replaced:
      // The shell ended and the server put a new one in its place. Nobody has used it.
      GestureFailurePresenter.reportAfterReturn(
        await closer(for: floating.home).closeTab(
          floating.tabID, confirmation: .confirmed("floating-pane-replaced")))
    case .moveOut(let paneIDs):
      // Links and files opened from the floating pane show in the focused slot behind it.
      let tabs = floating.tabs
      guard let behind = tabs.selectedTab, let target = focusedPane(in: behind) else { return }
      for paneID in paneIDs {
        do {
          try await commands(of: floating.home)?.movePaneToTab(
            paneID: paneID.rawValue, targetPaneID: target.rawValue)
        } catch {
          GestureFailurePresenter.report(error, "The pane could not be moved out.")
          continue
        }
        if await arrival(of: paneID, in: behind.id, of: floating) {
          reveal(paneID, in: floating.home)
        }
      }
    }
  }

  private func end() {
    guard let floating else { return }
    self.floating = nil
    floating.watch.cancel()
    floating.tabs.floatingTabID = nil
    floating.home.registry.floatingPaneID = nil
    floating.home.graph?.refreshManagedSSHViewers()
    let hadKeyboard = panel?.isKeyWindow == true
    panel?.dismiss()
    panel = nil
    let window = runtime.terminalRuntimeRegistry.mainWindow
    if hadKeyboard, NSApp.isActive, window?.isVisible == true { window?.makeKey() }
    runtime.focusMainWindowPane()
  }

  private func commands(of home: PaneHome) -> ServerSessionCommands? {
    if let graph = home.graph { return graph.sessionWriter.sessionCommands }
    return runtime.sessionCommands
  }

  private func closer(for home: PaneHome) -> PaneCloser {
    PaneCloser(
      sender: { PaneCloser.sender(for: self.commands(of: home)) },
      isPresent: { PaneCloser.isPresent($0, in: home.store) },
      layoutChanges: home.layoutChanges,
      isFloating: { PaneCloser.isFloating($0, in: home.store) })
  }
}
