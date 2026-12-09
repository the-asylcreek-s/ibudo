import AppKit
import IbudoAppShell
import IbudoCore
import IbudoStorage

/// Posts a macOS banner when a pane starts needing the user or finishes while Ibudo is not the
/// active app, and keeps the Dock badge equal to the bell's count.
@MainActor
final class PaneAlertNotifier {
  struct Banner: Equatable {
    var title: String
    var subtitle: String
    var body: String
    var paneID: PaneContentID
    var sound: Bool
  }

  private let store: PaneStatusStore
  private let config: @MainActor () -> IbudoConfig.Notifications
  private let isAppActive: @MainActor () -> Bool
  private let now: () -> Date
  private let locate: @MainActor (PaneContentID) -> PaneAttentionLocation?
  private let inboxCount: @MainActor () -> Int
  private let post: @MainActor (Banner) -> Void
  private let setBadge: @MainActor (String?) -> Void
  private let badgeDelay: Duration

  private var scheduler = PaneAlertScheduler()
  private var flushTask: Task<Void, Never>?
  /// Panes whose glyph asks something of the user. Only a change here can change the bell's count.
  private var counted: Set<PaneContentID> = []
  private var badgeTask: Task<Void, Never>?
  private var badge: String?

  /// `config` is read each time, so a settings change applies at once.
  init(
    store: PaneStatusStore = .shared,
    config: @escaping @MainActor () -> IbudoConfig.Notifications,
    isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive },
    now: @escaping () -> Date = Date.init,
    locate: @escaping @MainActor (PaneContentID) -> PaneAttentionLocation?,
    inboxCount: @escaping @MainActor () -> Int,
    post: @escaping @MainActor (Banner) -> Void,
    setBadge: @escaping @MainActor (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 },
    badgeDelay: Duration = .milliseconds(100)
  ) {
    self.store = store
    self.config = config
    self.isAppActive = isAppActive
    self.now = now
    self.locate = locate
    self.inboxCount = inboxCount
    self.post = post
    self.setBadge = setBadge
    self.badgeDelay = badgeDelay
    store.onAlert(self) { [weak self] alert in self?.receive(alert) }
    store.observe(self) { [weak self] paneID, status in self?.statusChanged(paneID, status) }
    // Status applied before the notifier started must count, or its clearing would never refresh.
    counted = Set(
      store.attentionItems.map(\.paneID).filter { Self.asksSomething(store.status(for: $0)) })
    if !counted.isEmpty { scheduleBadgeRefresh() }
  }

  // MARK: Banners

  private func receive(_ alert: PaneAlert) {
    guard !isAppActive(), config().macosEnabled else { return }
    scheduler.submit(alert, now: now())
    scheduleFlush()
  }

  /// Posts what is ready. The pane must still need the user, still be in a workspace, and Ibudo
  /// must still be in the background.
  func flush() {
    let settings = config()
    let background = !isAppActive()
    var locations: [PaneContentID: PaneAttentionLocation] = [:]
    let ready = scheduler.flush(now: now()) { alert in
      guard background, settings.macosEnabled, needsAttention(alert.paneID),
        let location = locate(alert.paneID)
      else { return false }
      locations[alert.paneID] = location
      return true
    }
    for alert in ready {
      guard let location = locations[alert.paneID] else { continue }
      let content = PaneAlertContent.make(alert, location: location)
      post(
        Banner(
          title: content.title, subtitle: content.subtitle, body: content.body,
          paneID: alert.paneID, sound: settings.soundEnabled))
    }
    scheduleFlush()
  }

  private func needsAttention(_ paneID: PaneContentID) -> Bool {
    store.attentionItems.contains { $0.paneID == paneID && $0.level != .working }
  }

  private func scheduleFlush() {
    flushTask?.cancel()
    flushTask = nil
    guard let next = scheduler.nextReadyAt else { return }
    let wait = max(0, next.timeIntervalSince(now()))
    flushTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(wait)) } catch { return }
      self?.flush()
    }
  }

  // MARK: Dock badge

  private func statusChanged(_ paneID: PaneContentID, _ status: PaneStatus) {
    let changed =
      Self.asksSomething(status) ? counted.insert(paneID).inserted : counted.remove(paneID) != nil
    if changed { scheduleBadgeRefresh() }
  }

  private static func asksSomething(_ status: PaneStatus) -> Bool {
    switch status.indicator {
    case .needsYou?, .failed?, .done?: true
    default: false
    }
  }

  /// Percent ticks and spinner changes arrive in bursts, so one refresh serves them all.
  private func scheduleBadgeRefresh() {
    guard badgeTask == nil else { return }
    badgeTask = Task { [weak self, badgeDelay] in
      do { try await Task.sleep(for: badgeDelay) } catch { return }
      self?.badgeTask = nil
      self?.refreshBadge()
    }
  }

  /// The label is the bell's count, shown whether or not Ibudo is active.
  func refreshBadge() {
    let count = inboxCount()
    let label = config().dockBadgeEnabled && count > 0 ? "\(count)" : nil
    guard label != badge else { return }
    badge = label
    setBadge(label)
  }
}

extension IbudoRuntime {
  /// Starts banners and the Dock badge for this app run. A click on a banner reveals its pane.
  func startPaneAlertNotifier() {
    let service = ImagePasteNotificationService.shared
    let notifier = PaneAlertNotifier(
      config: { [weak self] in
        self?.settingsConfiguration?.current.config.notifications
          ?? IbudoConfig.defaults.notifications
      },
      locate: { [weak self] in self?.paneAttentionLocator().locate($0) },
      inboxCount: { [weak self] in self?.paneAttentionInbox().count ?? 0 },
      post: { banner in
        Task {
          await service.notifyPaneStatus(
            title: banner.title, subtitle: banner.subtitle, body: banner.body,
            paneID: banner.paneID, sound: banner.sound)
        }
      })
    paneAlertNotifier = notifier
    service.bindPaneStatusResponseHandler { [weak self] response in
      self?.revealPane(response.paneID)
    }
    if let owner = settingsConfiguration {
      let previous = owner.didReload
      owner.didReload = { [weak notifier] configuration in
        previous?(configuration)
        notifier?.refreshBadge()
      }
    }
  }
}
