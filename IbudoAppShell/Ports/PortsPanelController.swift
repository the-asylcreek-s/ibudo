import Foundation
import IbudoCore
import Observation

@MainActor
@Observable
public final class PortsPanelController {
  public private(set) var snapshot = LocalPortSnapshot()
  public private(set) var isRefreshing = false
  public private(set) var actionMessage: String? {
    didSet { confirmationDismissal?.cancel() }
  }
  @ObservationIgnored private var confirmationDismissal: Task<Void, Never>?
  private let recordAction: @MainActor (PortsPanelAction, PortsPanelActionOutcome) -> Void
  private let routeURL: @MainActor (URL, PortScanTarget?) -> RelayedURL
  private var isActive = true
  private var revision = 0
  private let scan: @MainActor () async -> LocalPortSnapshot
  private let copyURL: @MainActor (String) -> Bool
  private let openURL: @MainActor (URL) -> Bool

  public init(
    scan: @escaping @MainActor () async -> LocalPortSnapshot = {
      LocalPortSnapshot(status: .unavailable)
    },
    copyURL: @escaping @MainActor (String) -> Bool = { _ in false },
    openURL: @escaping @MainActor (URL) -> Bool = { _ in false },
    routeURL: @escaping @MainActor (URL, PortScanTarget?) -> RelayedURL = { _, _ in .notNeeded },
    recordAction: @escaping @MainActor (PortsPanelAction, PortsPanelActionOutcome) -> Void = {
      _, _ in
    }
  ) {
    self.scan = scan
    self.routeURL = routeURL
    self.copyURL = copyURL
    self.openURL = openURL
    self.recordAction = recordAction
  }

  public func refresh() async {
    guard isActive else { return }
    // A panel reopened during a scan starts its own: the older one has lost its view.
    revision += 1
    let request = revision
    isRefreshing = true
    actionMessage = nil
    let result = await scan()
    guard request == revision else { return }
    isRefreshing = false
    guard !Task.isCancelled else { return }
    snapshot = keepingLastRows(result)
  }

  /// A scan that fails for the same host keeps the rows the panel already lists.
  private func keepingLastRows(_ result: LocalPortSnapshot) -> LocalPortSnapshot {
    guard result.status == .unavailable, result.target?.paneID == snapshot.target?.paneID,
      result.target?.resource == snapshot.target?.resource,
      result.host == nil || result.host?.identity.serverID == snapshot.host?.identity.serverID
    else { return result }
    return LocalPortSnapshot(
      status: result.status, scannedAt: snapshot.scannedAt, listeners: snapshot.listeners,
      host: snapshot.host, target: result.target)
  }

  public func setActive(_ active: Bool, preservingSnapshot: Bool = false) {
    isActive = active
    if !active {
      revision += 1
      if !preservingSnapshot { snapshot = LocalPortSnapshot(status: .unavailable) }
      isRefreshing = false
      actionMessage = nil
    }
  }

  public var hostLabel: String {
    if let target = snapshot.target { return "\(target.hostName) · TCP listeners" }
    guard let host = snapshot.host else { return "TCP listeners" }
    return "\(host.isLocal ? "This Mac" : host.name) · TCP listeners"
  }

  /// Another machine's port is reachable only through a relay, never as this Mac's localhost.
  private var needsRelay: Bool {
    snapshot.target != nil || snapshot.host?.isLocal == false
  }

  /// The URL a row's buttons act on, or nil when they are disabled. A relay reaches only a
  /// host's loopback.
  public func url(for listener: LocalPortListener) -> URL? {
    guard let url = LocalPortURLPolicy.url(for: listener),
      !needsRelay || RelayTarget(url: url) != nil
    else { return nil }
    return url
  }

  public func perform(_ action: PortsPanelAction, listener: LocalPortListener) {
    guard isActive, !isRefreshing else { return }
    actionMessage = nil
    // The list is not scanned again, so a restarted server with a new PID still opens.
    guard
      let current = snapshot.listeners.first(where: {
        $0.port == listener.port && $0.endpoints == listener.endpoints
      }),
      let listenerURL = url(for: current)
    else {
      actionMessage = "This listener is no longer available. Refresh and try again."
      recordAction(action, .unavailable)
      return
    }
    let url: URL
    switch routeURL(listenerURL, snapshot.target) {
    case .relayed(let relayed): url = relayed
    case .notNeeded where !needsRelay: url = listenerURL
    case .notNeeded, .failed, .sshPaneClosed:
      recordAction(action, .failed)
      return
    }
    switch action {
    case .copyURL:
      let copied = copyURL(url.absoluteString)
      actionMessage = copied ? "URL copied." : "Could not copy the URL."
      recordAction(action, copied ? .succeeded : .failed)
      if copied {
        confirmationDismissal = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          guard !Task.isCancelled else { return }
          self?.actionMessage = nil
        }
      }
    case .openInSystemBrowser:
      let opened = openURL(url)
      if !opened { actionMessage = "Could not open the system browser." }
      recordAction(action, opened ? .succeeded : .failed)
    }
  }
}

public enum PortsPanelAction: String {
  case copyURL = "copy_url"
  case openInSystemBrowser = "open_in_system_browser"
}

public enum PortsPanelActionOutcome: String {
  case succeeded
  case failed
  case unavailable
}
