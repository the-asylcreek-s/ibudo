import IbudoCore
import Observation
import os
import XCTest

@testable import IbudoAppShell

@MainActor
final class PaneStatusStoreOwnershipTests: XCTestCase {
  private final class Owner {}

  private let pane: PaneContentID = "pane"
  private let blocked = ProgramStatusRecord(id: "r", state: .blocked, updatedAt: 1)
  private let notification = PaneNotificationAttention(
    id: "n", title: "Build", body: "Done", deliveredAt: Date(timeIntervalSince1970: 2))

  func testReleaseClearsEverySourceTheOwnerWroteLast() {
    let store = PaneStatusStore()
    let owner = Owner()
    store.setRecords([blocked], for: pane, owner: owner)
    store.setNotification(notification, for: "other", owner: owner)
    store.setProgress(PaneStatus(indicator: .failed), for: "third", owner: owner)

    store.release(owner: owner)

    XCTAssertTrue(store.attentionItems.isEmpty)
    XCTAssertEqual(store.status(for: pane), .none)
    XCTAssertEqual(store.status(for: "third"), .none)
  }

  func testReleaseClearsUploadBar() {
    let store = PaneStatusStore()
    let owner = Owner()
    store.setUpload(40, for: pane, owner: owner)
    XCTAssertEqual(store.status(for: pane).bar, PaneProgressBar(percent: 40, tone: .accent))

    store.release(owner: owner)

    XCTAssertEqual(store.status(for: pane), .none)
  }

  func testReleaseKeepsWritesWithoutThatOwner() {
    let store = PaneStatusStore()
    let owner = Owner()
    store.setRecords([blocked], for: pane)
    store.setNotification(notification, for: pane, owner: owner)

    store.release(owner: owner)

    XCTAssertEqual(store.records(for: pane), [blocked])
    XCTAssertEqual(store.status(for: pane).indicator, .needsYou)
  }

  func testReplacementKeepsItsEntryWhetherTheOldOwnerReleasesAfterOrBefore() {
    let store = PaneStatusStore()
    let old = Owner()
    let replacement = Owner()
    store.setRecords([blocked], for: pane, owner: old)

    // The replacement publishes the same records, which changes nothing but still claims the pane.
    store.setRecords([blocked], for: pane, owner: replacement)
    store.release(owner: old)
    XCTAssertEqual(store.records(for: pane), [blocked])

    store.release(owner: replacement)
    XCTAssertTrue(store.records(for: pane).isEmpty)

    // Released first, then claimed: the replacement's records come back and stay.
    store.setRecords([blocked], for: pane, owner: old)
    store.release(owner: old)
    store.setRecords([blocked], for: pane, owner: replacement)
    store.release(owner: old)
    XCTAssertEqual(store.records(for: pane), [blocked])
  }

  func testUpdatingOnePaneDoesNotInvalidateAnotherPaneObserver() {
    let store = PaneStatusStore()
    let paneA: PaneContentID = "pane-a"
    let paneB: PaneContentID = "pane-b"
    let paneAInvalidated = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = store.status(for: paneA)
    } onChange: {
      paneAInvalidated.withLock { $0 = true }
    }

    store.setProgress(PaneStatus(indicator: .failed), for: paneB)
    XCTAssertFalse(
      paneAInvalidated.withLock { $0 },
      "Updating pane B must not invalidate observers of pane A")

    store.setProgress(PaneStatus(indicator: .failed), for: paneA)
    XCTAssertTrue(
      paneAInvalidated.withLock { $0 },
      "Updating pane A must invalidate observers of pane A")
  }
}
