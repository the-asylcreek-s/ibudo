import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
private final class NotifierFixture {
  let store = PaneStatusStore()
  let pane: PaneContentID = "p1"
  var now = Date(timeIntervalSince1970: 1000)
  var onScreen: Set<PaneContentID> = []
  var inFront = false
  var config = IbudoConfig.defaults.notifications
  var locations: [PaneContentID: PaneAttentionLocation] = [
    "p1": PaneAttentionLocation(workspaceName: "api", tabTitle: "server", paneTitle: "server")
  ]
  var inboxCount = 0
  private(set) var banners: [PaneAlertNotifier.Banner] = []
  private(set) var said: [String] = []
  private(set) var saidLevels: [PaneAttentionLevel] = []
  private(set) var withdrawn: [PaneContentID] = []
  private(set) var badges: [String?] = []
  private(set) var notifier: PaneAlertNotifier!

  init(seed: (PaneStatusStore) -> Void = { _ in }) {
    seed(store)
    notifier = PaneAlertNotifier(
      store: store, config: { [unowned self] in config },
      isPaneOnScreen: { [unowned self] in onScreen.contains($0) },
      isInFront: { [unowned self] in inFront },
      now: { [unowned self] in now }, locate: { [unowned self] in locations[$0] },
      inboxCount: { [unowned self] in inboxCount }, post: { [unowned self] in banners.append($0) },
      say: { [unowned self] in
        said.append($0)
        saidLevels.append($1)
      },
      withdraw: { [unowned self] in withdrawn.append($0) },
      setBadge: { [unowned self] in badges.append($0) }, badgeDelay: .milliseconds(1))
  }

  /// The pane finished and the server says so, and the alert for it is raised.
  func finish(app: String? = "make", owner: AnyObject? = nil) {
    store.setRecords([.init(state: .done, app: app, updatedAt: 5)], for: pane, owner: owner)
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
  func testAnAlertForAPaneOutOfSightPostsOnceTheWindowHasPassedWithItsLocationAndSound() {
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

  func testAnAlertForAPaneOnScreenIsDropped() {
    let fixture = NotifierFixture()
    fixture.onScreen = [fixture.pane]
    fixture.finish()
    fixture.onScreen = []
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testShowingThePaneBeforeTheWindowEndsDropsThePendingAlert() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.onScreen = [fixture.pane]
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testInFrontWhenTheWindowEndsSaysTheAlertInsteadOfPostingIt() {
    let fixture = NotifierFixture()
    fixture.store.setRecords(
      [.init(state: .blocked, kind: .permission, app: "claude", updatedAt: 5)], for: fixture.pane)
    fixture.store.raise(
      PaneAlert(
        paneID: fixture.pane, kind: .blocked, source: .record, app: "claude",
        blockedKind: .permission, updatedAt: 5))
    fixture.inFront = true
    fixture.flushAfterTheWindow()

    XCTAssertEqual(fixture.said, ["claude needs permission"])
    XCTAssertEqual(fixture.saidLevels, [.needsYou])
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testInFrontTheSoundIsPostedOnItsOwn() {
    let fixture = NotifierFixture()
    fixture.inFront = true
    fixture.config.soundEnabled = true
    fixture.finish()
    fixture.flushAfterTheWindow()

    XCTAssertEqual(fixture.said, ["make finished"])
    XCTAssertEqual(fixture.saidLevels, [.finished(.done)])
    XCTAssertEqual(fixture.banners.map(\.soundOnly), [true])
    XCTAssertEqual(fixture.banners.map(\.sound), [true])
    XCTAssertTrue(fixture.notifier.isBannerWanted(for: fixture.pane))
  }

  func testInFrontWithMacOSNotificationsOffOnlyTheWordsRemain() {
    let fixture = NotifierFixture()
    fixture.inFront = true
    fixture.config.macosEnabled = false
    fixture.config.soundEnabled = true
    fixture.finish()
    fixture.flushAfterTheWindow()

    XCTAssertEqual(fixture.said, ["make finished"])
    XCTAssertTrue(fixture.banners.isEmpty)
  }

  func testTheBannerIsWithdrawnOnceThePaneNoLongerNeedsTheUser() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.withdrawn.isEmpty)

    fixture.store.setRecords([.init(state: .working, updatedAt: 6)], for: fixture.pane)
    XCTAssertEqual(fixture.withdrawn, [fixture.pane])
  }

  func testALostConnectionKeepsTheBanner() {
    let fixture = NotifierFixture()
    let owner = NSObject()
    fixture.finish(owner: owner)
    fixture.flushAfterTheWindow()

    fixture.store.release(owner: owner)
    XCTAssertTrue(fixture.withdrawn.isEmpty)

    // The connection is back with the same record, and then the user deals with it.
    fixture.finish()
    XCTAssertTrue(fixture.withdrawn.isEmpty)
    fixture.store.setRecords([], for: fixture.pane)
    XCTAssertEqual(fixture.withdrawn, [fixture.pane])
  }

  func testAPaneDealtWithWhileDisconnectedLosesItsBannerOnReconnect() {
    let idle = ProgramStatusRecord(state: .idle, updatedAt: 6)
    let working = ProgramStatusRecord(state: .working, updatedAt: 6)
    for records in [[], [idle], [working]] {
      let fixture = NotifierFixture()
      let owner = NSObject()
      fixture.finish(owner: owner)
      fixture.flushAfterTheWindow()
      fixture.store.release(owner: owner)

      fixture.store.setRecords(records, for: fixture.pane)
      XCTAssertEqual(fixture.withdrawn, [fixture.pane])
    }
  }

  func testOnlyBannersOfPanesThatAreGoneAreWithdrawnAsUnreachable() {
    let fixture = NotifierFixture()
    fixture.finish()
    fixture.flushAfterTheWindow()
    fixture.notifier.withdrawUnreachable()
    XCTAssertTrue(fixture.withdrawn.isEmpty)
    XCTAssertTrue(fixture.notifier.isBannerWanted(for: fixture.pane))

    fixture.locations = [:]
    fixture.notifier.withdrawUnreachable()
    XCTAssertEqual(fixture.withdrawn, [fixture.pane])
    XCTAssertFalse(fixture.notifier.isBannerWanted(for: fixture.pane))
  }

  func testAwayWithMacOSNotificationsDisabledNothingIsPostedOrSaid() {
    let fixture = NotifierFixture()
    fixture.config.macosEnabled = false
    fixture.finish()
    fixture.flushAfterTheWindow()
    XCTAssertTrue(fixture.banners.isEmpty)
    XCTAssertTrue(fixture.said.isEmpty)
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
