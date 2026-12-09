import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
private final class NotifierFixture {
  let store = PaneStatusStore()
  let pane: PaneContentID = "p1"
  var now = Date(timeIntervalSince1970: 1000)
  var isActive = false
  var config = IbudoConfig.defaults.notifications
  var locations: [PaneContentID: PaneAttentionLocation] = [
    "p1": PaneAttentionLocation(workspaceName: "api", tabTitle: "server", paneTitle: "server")
  ]
  var inboxCount = 0
  private(set) var banners: [PaneAlertNotifier.Banner] = []
  private(set) var badges: [String?] = []
  private(set) var notifier: PaneAlertNotifier!

  init(seed: (PaneStatusStore) -> Void = { _ in }) {
    seed(store)
    notifier = PaneAlertNotifier(
      store: store, config: { [unowned self] in config }, isAppActive: { [unowned self] in isActive },
      now: { [unowned self] in now }, locate: { [unowned self] in locations[$0] },
      inboxCount: { [unowned self] in inboxCount }, post: { [unowned self] in banners.append($0) },
      setBadge: { [unowned self] in badges.append($0) }, badgeDelay: .milliseconds(1))
  }

  /// The pane finished and the server says so, and the alert for it is raised.
  func finish(app: String? = "make") {
    store.setRecords([.init(state: .done, app: app, updatedAt: 5)], for: pane)
    store.raise(PaneAlert(paneID: pane, kind: .done, source: .record, app: app, updatedAt: 5))
  }

  func flushAfterTheWindow() {
    now = now.addingTimeInterval(PaneAlertScheduler.coalesceWindow)
    notifier.flush()
  }

  func waitForBadges(_ count: Int) async throws {
    for _ in 0..<1000 {
      if badges.count >= count { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Expected \(count) badge updates, got \(badges)")
  }
}

@MainActor
final class PaneAlertNotifierTests: XCTestCase {
  func testABackgroundAlertPostsOnceTheWindowHasPassedWithItsLocationAndSound() {
    let fixture = NotifierFixture()
    fixture.config.soundEnabled = true
    fixture.finish()

    fixture.notifier.flush()
    XCTAssertTrue(fixture.banners.isEmpty)

    fixture.flushAfterTheWindow()
    XCTAssertEqual(
      fixture.banners,
      [
        .init(
          title: "make finished", subtitle: "api › server", body: "make finished",
          paneID: fixture.pane, sound: true)
      ])
  }

  func testSoundStaysOffUnlessConfigured() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.flushAfterTheWindow()
    XCTAssertEqual(fixture.banners.map(\.sound), [false])
  }

  func testAnAlertWhileIbudoIsActiveIsDropped() {
    let fixture = NotifierFixture()
    fixture.isActive = true
    fixture.finish()
    fixture.isActive = false
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testBecomingActiveBeforeTheWindowEndsDropsThePendingAlert() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.isActive = true
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testDisabledMacOSNotificationsPostNothing() {
    let fixture = NotifierFixture()
    fixture.config.macosEnabled = false
    fixture.finish()
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testAPaneThatNoLongerNeedsAttentionIsDropped() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.store.setRecords([], for: fixture.pane)
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testAPaneThatIsNoLongerOpenIsDropped() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.locations = [:]
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testTheDockBadgeFollowsTheBellCountAndClearsWhenDisabledOrEmpty() async throws {
    let fixture = NotifierFixture()
    fixture.inboxCount = 2
    fixture.store.setRecords([.init(state: .done, updatedAt: 5)], for: fixture.pane)
    try await fixture.waitForBadges(1)
    XCTAssertEqual(fixture.badges, ["2"])

    fixture.notifier.refreshBadge()
    XCTAssertEqual(fixture.badges, ["2"], "An unchanged label is not set again")

    fixture.config.dockBadgeEnabled = false
    fixture.notifier.refreshBadge()
    XCTAssertEqual(fixture.badges, ["2", nil])

    fixture.config.dockBadgeEnabled = true
    fixture.notifier.refreshBadge()
    fixture.inboxCount = 0
    fixture.notifier.refreshBadge()
    XCTAssertEqual(fixture.badges, ["2", nil, "2", nil])
  }

  func testStatusFromBeforeTheNotifierStartedCountsAndClearsTheBadge() async throws {
    let fixture = NotifierFixture { store in
      store.setRecords([.init(state: .done, updatedAt: 5)], for: "p1")
    }
    fixture.inboxCount = 1
    try await fixture.waitForBadges(1)

    fixture.inboxCount = 0
    fixture.store.setRecords([], for: fixture.pane)
    try await fixture.waitForBadges(2)
    XCTAssertEqual(fixture.badges, ["1", nil])
  }

  func testProgressTicksDoNotRefreshTheBadge() async throws {
    let fixture = NotifierFixture()
    fixture.inboxCount = 1
    fixture.store.setRecords([.init(state: .working, progress: 10, updatedAt: 1)], for: fixture.pane)
    fixture.store.setRecords([.init(state: .working, progress: 20, updatedAt: 2)], for: fixture.pane)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertTrue(fixture.badges.isEmpty)
  }
}
