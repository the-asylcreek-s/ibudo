import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime

extension PortScanTarget {
  /// Nil when `paneID` is not an SSH pane in `store`.
  @MainActor
  init?(paneID: PaneContentID, in store: WorkspaceTabStore, registry: TerminalRuntimeRegistry) {
    guard
      let context = store.tabs.lazy.flatMap(\.paneContents)
        .first(where: { $0.id == paneID && $0.kind == .sshTerminal })?.sshTerminalContext
    else { return nil }
    let capability = registry.sshRemoteCapabilitySnapshot(for: paneID)
    self.init(
      paneID: paneID, hostName: context.resolvedDisplayLabel, resource: context.serverResource,
      connected: context.connection?.state == .connected,
      sessionID: capability?.state == .ready ? capability?.sessionID : nil)
  }

  /// The panel follows the terminal used last: an SSH pane lists its host, anything else the
  /// owning server.
  @MainActor
  static func lastUsed(in store: WorkspaceTabStore, registry: TerminalRuntimeRegistry)
    -> PortScanTarget?
  {
    store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID.flatMap {
      PortScanTarget(paneID: $0, in: store, registry: registry)
    }
  }

  /// Whether the pane the list came from is still there, connected, on the same connection. The
  /// relay opens a listener for any pane ID, so this is checked before asking it.
  @MainActor
  func isCurrent(in workspaces: WorkspaceStore) -> Bool {
    guard let owner = workspaces.workspace(containingPaneContentID: paneID),
      let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID }),
      let context = tab.paneContents.first(where: { $0.id == paneID && $0.kind == .sshTerminal })?
        .sshTerminalContext
    else { return false }
    return context.serverResource == resource && context.connection?.state == .connected
  }

  /// Why a listed port can no longer open, or nil while its connection is the one that was scanned.
  @MainActor
  func failure(in workspaces: WorkspaceStore) -> RelayedURL? {
    if isCurrent(in: workspaces) { return nil }
    return workspaces.workspace(containingPaneContentID: paneID) == nil ? .sshPaneClosed : .failed
  }
}

extension IbudoRuntime {
  func makePortsPanelController() -> PortsPanelController {
    PortsPanelController(
      scan: { [weak self] in
        guard let self else { return LocalPortSnapshot(status: .unavailable) }
        let target = PortScanTarget.lastUsed(
          in: selectedWorkspaceTabStore, registry: terminalRuntimeRegistry)
        let snapshot = await localPortScanner.scan(target)
        if let target {
          loopbackRelay.learnPorts(from: snapshot, sshPaneID: target.paneID.rawValue)
        }
        return snapshot
      },
      copyURL: { [weak self] in self?.browserPasteboardCopyResult($0) ?? false },
      openURL: { [weak self] url in
        self?.browserExternalURLOpener.open(
          BrowserExternalOpenRequest(
            url: url, source: .action("ports.open_in_system_browser"), disposition: .systemBrowser)
        ) == .accepted
      },
      routeURL: { [weak self] in self?.relayedPortURL($0, target: $1) ?? .failed },
      recordAction: { [weak self] action, outcome in
        self?.runtimeTraceRecorder.startSpan(
          name: "ports.panel.action", category: .action,
          attributes: [
            "ports.action": .string(action.rawValue),
            "ports.outcome": .string(outcome.rawValue),
          ]
        ).finish(status: outcome == .succeeded ? .succeeded : .failed)
      })
  }
}
