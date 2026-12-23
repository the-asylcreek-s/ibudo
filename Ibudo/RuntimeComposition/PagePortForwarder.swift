import AppKit
import IbudoBrowserRuntime
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// While a browser pane shows a page on a remote host, forwards that host's other listening ports
/// to the same numbers on this Mac, so the page's calls to `localhost` reach them.
@MainActor
final class PagePortForwarder {
  private let browserStore: BrowserRuntimeStore
  private let workspaceStore: WorkspaceStore
  private let registry: TerminalRuntimeRegistry
  private let scanner: any LocalPortScanning
  private let relay: @MainActor () -> LoopbackRelay?
  /// False on the owning Mac, whose own pages reach its ports directly.
  private let forwardsOwnerPorts: Bool
  /// Executable names of the apps open on this Mac. macOS also lists plain tools such as `node`.
  var openApps: @MainActor () -> Set<String> = {
    Set(
      NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.pathExtension == "app" }
        .compactMap { $0.executableURL?.lastPathComponent })
  }
  /// By route (an SSH pane, or nil for the owner): the connection being scanned, and the one last
  /// scanned for the pages now open.
  private var scanning: [PaneContentID?: PortScanTarget?] = [:]
  private var scanned: [PaneContentID?: PortScanTarget?] = [:]

  init(
    browserStore: BrowserRuntimeStore, workspaceStore: WorkspaceStore,
    registry: TerminalRuntimeRegistry, scanner: any LocalPortScanning,
    relay: @escaping @MainActor () -> LoopbackRelay?, forwardsOwnerPorts: Bool = false
  ) {
    self.browserStore = browserStore
    self.workspaceStore = workspaceStore
    self.registry = registry
    self.scanner = scanner
    self.relay = relay
    self.forwardsOwnerPorts = forwardsOwnerPorts
  }

  /// A page on the route is loading through the relay.
  func pageLoaded(through route: PaneContentID?) {
    var target: PortScanTarget?
    if let route {
      guard let current = self.target(of: route), current.connected, current.sessionID != nil
      else { return }
      target = current
    } else if !forwardsOwnerPorts {
      return
    }
    guard scanning[route] != .some(target), let relay = relay() else { return }
    scanning[route] = .some(target)
    // Only the first load waits: later ones must not pay for a scan on every navigation.
    let hold =
      scanned[route] == .some(target)
      ? nil : relay.holdConnections(sshPaneID: route?.rawValue)
    scanned[route] = .some(target)
    let scanner = scanner
    Task { [weak self] in
      let snapshot = await scanner.scan(target)
      self?.apply(snapshot, route: route, target: target)
      hold?.cancel()
    }
  }

  /// The pane's host can be scanned now. A page restored with its pane loads before that.
  func paneReady(_ paneID: PaneContentID) {
    guard browserStore.openLoopbackRoutes.contains(paneID),
      scanned[paneID] != .some(target(of: paneID))
    else { return }
    pageLoaded(through: paneID)
  }

  /// A pane's row can say it is connected after its helper was already ready.
  func rowsChanged() {
    for case let paneID? in browserStore.openLoopbackRoutes { paneReady(paneID) }
  }

  /// Closes the forwards of routes that no open page uses.
  func pagesChanged() {
    let routes = browserStore.openLoopbackRoutes
    scanned = scanned.filter { routes.contains($0.key) }
    if relay()?.dropForwards(keeping: Set(routes.map { $0?.rawValue })) == true { scanOpenPages() }
  }

  /// A closed pane can leave forwards unused, or free a port another route's page wants.
  func panesRemoved() {
    pagesChanged()
    scanOpenPages()
  }

  /// Another route's page may want the ports that were just freed.
  private func scanOpenPages() {
    for route in browserStore.openLoopbackRoutes { pageLoaded(through: route) }
  }

  private func apply(
    _ snapshot: LocalPortSnapshot, route: PaneContentID?, target: PortScanTarget?
  ) {
    // A newer connection's scan replaces this one.
    guard scanning[route] == .some(target) else { return }
    scanning[route] = nil
    // A failed scan leaves the forwards as they are.
    guard snapshot.status == .ready || snapshot.status == .empty,
      browserStore.openLoopbackRoutes.contains(route),
      route.flatMap({ self.target(of: $0) }) == target, let relay = relay()
    else { return }
    let taken = relay.setForwards(
      LocalPortURLPolicy.pageForwards(for: snapshot.listeners, sshPaneID: route?.rawValue),
      sshPaneID: route?.rawValue)
    let notice = notice(for: taken, listeners: snapshot.listeners, route: route, relay: relay)
    browserStore.setPortNotice(notice, sshPaneID: route)
  }

  private func target(of paneID: PaneContentID) -> PortScanTarget? {
    workspaceStore.workspace(containingPaneContentID: paneID).flatMap {
      PortScanTarget(paneID: paneID, in: $0.tabStore, registry: registry)
    }
  }

  private func notice(
    for taken: [UInt16], listeners: [LocalPortListener], route: PaneContentID?, relay: LoopbackRelay
  ) -> String? {
    // A port Ibudo already brought here from the same host works for this page too.
    let reached = relay.reachedPorts().filter {
      isSameHost($0.sshPaneID.map { PaneContentID($0) }, route)
    }
    // An app open on both Macs holds its port on both, and is not part of the page.
    let apps = taken.isEmpty ? [] : openApps()
    let shared = Set(listeners.filter { apps.contains($0.command ?? "") }.map(\.port))
    let missing = taken.filter { port in
      !shared.contains(Int(port)) && !reached.contains { $0.port == port }
    }
    guard !missing.isEmpty else { return nil }
    let list = missing.map(String.init).joined(separator: ", ")
    return missing.count == 1
      ? "Port \(list) is in use on this Mac, so calls to it will not reach this page's host."
      : "Ports \(list) are in use on this Mac, so calls to them will not reach this page's host."
  }

  private func isSameHost(_ first: PaneContentID?, _ second: PaneContentID?) -> Bool {
    if first == second { return true }
    guard let first = profileID(of: first), let second = profileID(of: second) else { return false }
    return first == second
  }

  private func profileID(of route: PaneContentID?) -> UUID? {
    guard let route,
      let context = workspaceStore.workspace(containingPaneContentID: route)?.tabStore.tabs.lazy
        .flatMap(\.paneContents).first(where: { $0.id == route })?.sshTerminalContext
    else { return nil }
    switch context.launchIdentity {
    case .profile(let profileID, _, _): return profileID
    }
  }
}
