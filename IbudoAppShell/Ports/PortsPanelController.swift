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
  private let scan: @MainActor (LocalPortRefreshReason) async -> LocalPortSnapshot
  private let copyURL: @MainActor (String) -> Bool
  private let openURL: @MainActor (URL) -> Bool
  private let now: @MainActor () -> Date

  public init(
    scan: @escaping @MainActor (LocalPortRefreshReason) async -> LocalPortSnapshot = { _ in
      LocalPortSnapshot(status: .unavailable)
    },
    copyURL: @escaping @MainActor (String) -> Bool = { _ in false },
    openURL: @escaping @MainActor (URL) -> Bool = { _ in false },
    now: @escaping @MainActor () -> Date = Date.init,
    recordAction: @escaping @MainActor (PortsPanelAction, PortsPanelActionOutcome) -> Void = {
      _, _ in
    }
  ) {
    self.scan = scan
    self.copyURL = copyURL
    self.openURL = openURL
    self.now = now
    self.recordAction = recordAction
  }

  public func activate() async {
    await refresh(reason: .initial)
  }

  public func refresh(reason: LocalPortRefreshReason = .manual) async {
    guard !isRefreshing else { return }
    isRefreshing = true
    actionMessage = nil
    snapshot = await scan(reason)
    isRefreshing = false
  }

  public func isStale(at date: Date) -> Bool {
    switch snapshot.status {
    case .ready, .empty, .partial:
      return snapshot.freshness?.isStale(at: date) ?? true
    default:
      return true
    }
  }

  public var hostLabel: String {
    snapshot.host.map { "\($0.name) · TCP listeners" } ?? "This Mac · TCP listeners"
  }

  public var canUseListenerURLs: Bool { snapshot.host?.isLocal ?? true }

  public func perform(_ action: PortsPanelAction, listener: LocalPortListener) async {
    guard !isRefreshing else { return }
    let originalHost = snapshot.host?.identity
    actionMessage = nil
    if isStale(at: now()) || listener.freshness?.isStale(at: now()) == true {
      await refresh()
    }
    guard !isStale(at: now()),
      originalHost == snapshot.host?.identity,
      canUseListenerURLs,
      let current = snapshot.listeners.first(where: { $0.id == listener.id }),
      current.endpoints == listener.endpoints,
      current.freshness?.isStale(at: now()) != true,
      let url = LocalPortURLPolicy.url(for: current)
    else {
      actionMessage =
        canUseListenerURLs
        ? "This listener is no longer available. Refresh and try again."
        : "Opening this host's ports requires a configured access route."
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
