import AppKit
import IbudoAppShell
import IbudoCore
import IbudoStorage

/// Tells the user when a pane they cannot see starts needing them or finishes: in words beside the
/// bell while ibùdó is in front, in a macOS banner when it is not. Removes the banner once the pane
/// no longer needs them, and keeps the Dock badge equal to the bell's count.
@MainActor
final class PaneAlertNotifier {
  struct Banner: Equatable {
    var title: String
    var subtitle: String
    var body: String
    var paneID: PaneContentID
    var sound: Bool
    /// Posted while in front, where the bell takes the banner's place.
    var soundOnly = false
  }

  private let store: PaneStatusStore
  private let config: @MainActor () -> IbudoConfig.Notifications
  private let isPaneOnScreen: @MainActor (PaneContentID) -> Bool
  private let isInFront: @MainActor () -> Bool
  private let now: () -> Date
  private let locate: @MainActor (PaneContentID) -> PaneAttentionLocation?
  private let inboxCount: @MainActor () -> Int
  private let post: @MainActor (Banner) -> Void
  private let say: @MainActor (String, PaneAttentionLevel) -> Void
  private let withdraw: @MainActor (PaneContentID) -> Void
  private let setBadge: @MainActor (String?) -> Void
  private let badgeDelay: Duration

  private var scheduler = PaneAlertScheduler()
  private var flushTask: Task<Void, Never>?
  /// Panes whose banner may still be in Notification Center.
  private var posted: Set<PaneContentID> = []
  /// Panes whose glyph asks something of the user. Only a change here can change the bell's count.
  private var counted: Set<PaneContentID> = []
  private var badgeTask: Task<Void, Never>?
  private var badge: String?

  /// `config` is read each time, so a settings change applies at once.
  init(
    store: PaneStatusStore = .shared,
    config: @escaping @MainActor () -> IbudoConfig.Notifications,
    isPaneOnScreen: @escaping @MainActor (PaneContentID) -> Bool,
    isInFront: @escaping @MainActor () -> Bool,
    now: @escaping () -> Date = Date.init,
    locate: @escaping @MainActor (PaneContentID) -> PaneAttentionLocation?,
    inboxCount: @escaping @MainActor () -> Int,
    post: @escaping @MainActor (Banner) -> Void,
    say: @escaping @MainActor (String, PaneAttentionLevel) -> Void,
    withdraw: @escaping @MainActor (PaneContentID) -> Void,
    setBadge: @escaping @MainActor (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 },
    badgeDelay: Duration = .milliseconds(100)
  ) {
    self.store = store
    self.config = config
    self.isPaneOnScreen = isPaneOnScreen
    self.isInFront = isInFront
    self.now = now
    self.locate = locate
    self.inboxCount = inboxCount
    self.post = post
    self.say = say
    self.withdraw = withdraw
    self.setBadge = setBadge
    self.badgeDelay = badgeDelay
    store.onAlert(self) { [weak self] alert in self?.receive(alert) }
    store.observe(self) { [weak self] paneID, status in self?.statusChanged(paneID, status) }
    // Status applied before the notifier started must count, or its clearing would never refresh.
    counted = Set(
      store.attentionItems.compactMap(\.paneID)
        .filter { Self.asksSomething(store.status(for: $0)) })
    if !counted.isEmpty { scheduleBadgeRefresh() }
  }

  // MARK: Banners

  private func receive(_ alert: PaneAlert) {
    guard !isPaneOnScreen(alert.paneID) else { return }
    scheduler.submit(alert, now: now())
    scheduleFlush()
  }

  /// Delivers what is ready. The pane must still need the user, still be in a workspace, and still
  /// be out of the user's sight.
  func flush() {
    let settings = config()
    let inFront = isInFront()
    var locations: [PaneContentID: PaneAttentionLocation] = [:]
    let ready = scheduler.flush(now: now()) { alert in
      guard inFront || settings.macosEnabled, needsAttention(alert.paneID),
        !isPaneOnScreen(alert.paneID), let location = locate(alert.paneID)
      else { return false }
      locations[alert.paneID] = location
      return true
    }
    for alert in ready {
      guard let location = locations[alert.paneID] else { continue }
      let content = PaneAlertContent.make(alert, location: location)
      if inFront {
        say(content.title, Self.level(alert.kind))
        // The macOS setting governs the sound, not the words.
        guard settings.macosEnabled, settings.soundEnabled else { continue }
      }
      posted.insert(alert.paneID)
      post(
        Banner(
          title: content.title, subtitle: content.subtitle, body: content.body,
          paneID: alert.paneID, sound: settings.soundEnabled, soundOnly: inFront))
    }
    scheduleFlush()
  }

  /// False once the banner was withdrawn, which can happen while macOS still asks for permission.
  func isBannerWanted(for paneID: PaneContentID) -> Bool { posted.contains(paneID) }

  /// Removes the banners of panes that are gone, like those of a server that was turned off.
  /// Clicking one would do nothing.
  func withdrawUnreachable() {
    for paneID in posted where locate(paneID) == nil {
      posted.remove(paneID)
      withdraw(paneID)
    }
  }

  private func needsAttention(_ paneID: PaneContentID) -> Bool {
    store.attentionItems.contains { $0.paneID == paneID && $0.level != .working }
  }

  private static func level(_ kind: PaneAlert.Kind) -> PaneAttentionLevel {
    switch kind {
    case .blocked: .needsYou
    case .done: .finished(.done)
    case .failed: .finished(.failed)
    }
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

  // MARK: Status changes

  private func statusChanged(_ paneID: PaneContentID, _ status: PaneStatus) {
    let asks = Self.asksSomething(status)
    // A lost connection also clears the status, but the pane may still need the user.
    if !asks, !store.isReleasing, posted.remove(paneID) != nil { withdraw(paneID) }
    guard asks ? counted.insert(paneID).inserted : counted.remove(paneID) != nil else { return }
    scheduleBadgeRefresh()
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
  /// ibùdó is the active app and its main window is on screen.
  var isInFront: Bool {
    guard NSApp.isActive, let window = terminalRuntimeRegistry.mainWindow else { return false }
    return window.isVisible && !window.isMiniaturized
  }

  /// Starts pane alerts and the Dock badge for this app run. A click on a banner reveals its pane.
  func startPaneAlertNotifier() {
    let service = ImagePasteNotificationService.shared
    let config: @MainActor () -> IbudoConfig.Notifications = { [weak self] in
      self?.settingsConfiguration?.current.config.notifications
        ?? IbudoConfig.defaults.notifications
    }
    let notifier = PaneAlertNotifier(
      config: config,
      isPaneOnScreen: { [weak self] in
        guard let self else { return false }
        return panePopup.hasKeyboard($0) || isInFront && isPaneDisplayed($0)
      },
      isInFront: { service.isInFront() },
      locate: { [weak self] in self?.paneAttentionLocator().locate($0) },
      inboxCount: { [weak self] in self?.paneAttentionInbox().count ?? 0 },
      post: { [weak self] banner in
        Task {
          await service.notifyPaneStatus(
            title: banner.title, subtitle: banner.subtitle, body: banner.body,
            paneID: banner.paneID, sound: banner.sound, soundOnly: banner.soundOnly,
            isStillWanted: { self?.paneAlertNotifier?.isBannerWanted(for: banner.paneID) == true })
        }
      },
      say: { service.say($0, level: $1) },
      withdraw: { ImagePasteNotificationService.removePaneStatusNotification(for: $0) })
    paneAlertNotifier = notifier
    BellStore.shared.onCountChanged = { [weak notifier] in notifier?.refreshBadge() }
    BellStore.shared.server = { [weak self] paneID in
      self?.remoteServers.liveGraphs.first {
        $0.workspaceStore.workspace(containingPaneContentID: paneID) != nil
      }?.serverID
    }
    remoteServers.onGraphsChanged = { [weak self, weak notifier] in
      notifier?.withdrawUnreachable()
      self?.panePopup.reconcile()
      self?.floatingPane.reconcile()
    }
    service.isInFront = { [weak self] in self?.isInFront == true }
    service.isMacOSEnabled = { config().macosEnabled }
    remoteServers.notices = service
    remoteServers.showServerSettings = { [weak self] in self?.openSettings(showsServers: true) }
    fileSearchRuntimeStore.notices = service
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
