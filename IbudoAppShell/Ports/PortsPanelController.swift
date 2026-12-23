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
  private let allowsListenerURLs: Bool
  private let routeURL: (@MainActor (URL) -> URL?)?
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
    allowsListenerURLs: Bool = true,
    routeURL: (@MainActor (URL) -> URL?)? = nil,
    recordAction: @escaping @MainActor (PortsPanelAction, PortsPanelActionOutcome) -> Void = {
      _, _ in
    }
  ) {
    self.scan = scan
    self.allowsListenerURLs = allowsListenerURLs
    self.routeURL = routeURL
    self.copyURL = copyURL
    self.openURL = openURL
    self.recordAction = recordAction
  }

  public func refresh() async {
    guard isActive, !isRefreshing else { return }
    let request = revision
    isRefreshing = true
    actionMessage = nil
    let result = await scan()
    guard request == revision else { return }
    isRefreshing = false
    guard !Task.isCancelled else { return }
    snapshot = keepingLastRows(result)
  }

  /// A scan that fails for the same owner keeps the rows the panel already lists.
  private func keepingLastRows(_ result: LocalPortSnapshot) -> LocalPortSnapshot {
    guard [.failed, .cancelled, .unavailable].contains(result.status),
      result.host == nil || result.host?.identity.serverID == snapshot.host?.identity.serverID
    else { return result }
    return LocalPortSnapshot(
      status: result.status, scannedAt: snapshot.scannedAt, listeners: snapshot.listeners,
      freshness: snapshot.freshness, diagnostics: result.diagnostics, host: snapshot.host)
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
    snapshot.host.map { "\($0.name) · TCP listeners" } ?? "This Mac · TCP listeners"
  }

  public var canUseListenerURLs: Bool {
    allowsListenerURLs && isActive && (routeURL != nil || (snapshot.host?.isLocal ?? true))
  }

  public func perform(_ action: PortsPanelAction, listener: LocalPortListener) {
    guard !isRefreshing else { return }
    guard canUseListenerURLs else {
      actionMessage = "Opening this host's ports requires a configured access route."
      recordAction(action, .unavailable)
      return
    }
    actionMessage = nil
    // The list is not scanned again, so a restarted server with a new PID still opens.
    guard
      let current = snapshot.listeners.first(where: {
        $0.port == listener.port && $0.endpoints == listener.endpoints
      }),
      let listenerURL = LocalPortURLPolicy.url(for: current)
    else {
      actionMessage = "This listener is no longer available. Refresh and try again."
      recordAction(action, .unavailable)
      return
    }
    let routed = routeURL.map { $0(listenerURL) } ?? listenerURL
    guard let url = routed else {
      actionMessage = "Opening this host's ports requires a configured access route."
      recordAction(action, .unavailable)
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
