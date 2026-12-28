import AppKit
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
private final class AlertSink {
  private(set) var alerts: [PaneAlert] = []

  init(_ store: PaneStatusStore) {
    store.onAlert(self) { [weak self] in self?.alerts.append($0) }
  }
}

@MainActor
final class PaneAlertCoordinatorTests: XCTestCase {
  private func blocked(at updatedAt: Int64) -> ProgramStatusRecord {
    .init(state: .blocked, kind: .permission, app: "claude", message: "Run it?", updatedAt: updatedAt)
  }

  private func waitUntil(_ what: String, _ condition: () async -> Bool) async throws {
    for _ in 0..<1000 {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Timed out waiting for \(what)")
  }

  func testFirstMetadataIsABaselineAndTheNextChangeRaisesOnce() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    let sink = AlertSink(fixture.statuses)
    let pane = fixture.pane.rawValue

    fixture.coordinator.applyServerMetadata(.init(programStatus: [pane: [blocked(at: 5)]]))
    fixture.coordinator.applyServerMetadata(.init(programStatus: [pane: [blocked(at: 5)]]))
    XCTAssertTrue(sink.alerts.isEmpty)

    fixture.coordinator.applyServerMetadata(
      .init(programStatus: [pane: [.init(state: .done, app: "make", updatedAt: 9)]]))
    XCTAssertEqual(sink.alerts.map(\.paneID), [fixture.pane])
    XCTAssertEqual(sink.alerts.map(\.kind), [.done])
    XCTAssertEqual(sink.alerts.first?.app, "make")
  }

  func testReplacementCoordinatorDoesNotRaiseWhatItsPredecessorAlreadyKnew() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    let sink = AlertSink(fixture.statuses)
    let pane = fixture.pane.rawValue
    fixture.coordinator.applyServerMetadata(.init(programStatus: [pane: [blocked(at: 5)]]))

    let successor = fixture.startCoordinator(replacing: fixture.coordinator)
    defer { successor.stopObservingNotifications() }
    successor.applyServerMetadata(.init(programStatus: [pane: [blocked(at: 5)]]))
    XCTAssertTrue(sink.alerts.isEmpty)

    successor.applyServerMetadata(
      .init(programStatus: [pane: [.init(state: .error, updatedAt: 8)]]))
    XCTAssertEqual(sink.alerts.map(\.kind), [.failed])
  }

  func testFocusedPaneNotificationWaitsInTheBackgroundAndIsAcknowledgedOnActivation() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    let sink = AlertSink(fixture.statuses)
    fixture.focusPane()
    try await waitUntil("the first history") { await fixture.owner.activityWaits >= 1 }

    await fixture.owner.addNotification("fresh", terminal: fixture.pane.rawValue)
    try await waitUntil("the alert") { sink.alerts.count == 1 }
    XCTAssertEqual(fixture.coordinator.unreadNotificationCount(for: fixture.pane), 1)
    let acknowledgements = { await fixture.owner.methods.filter {
      $0 == "activity.acknowledge_terminal_notifications" }.count }
    let beforeActivation = await acknowledgements()
    XCTAssertEqual(beforeActivation, 0)

    fixture.isActive.value = true
    fixture.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    try await waitUntil("the acknowledgement") { await acknowledgements() == 1 }
  }

  func testNotificationRowsAlreadyUnreadAtStartAreABaselineAndOnlyNewOnesRaise() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    fixture.stop()
    let pane = fixture.pane.rawValue
    await fixture.owner.addNotification("historical", terminal: pane, active: false)
    let sink = AlertSink(fixture.statuses)
    let coordinator = fixture.startCoordinator()
    defer { coordinator.stopObservingNotifications() }
    try await waitUntil("the first history") {
      coordinator.unreadNotificationCount(for: fixture.pane) == 1
    }
    XCTAssertTrue(sink.alerts.isEmpty)

    await fixture.owner.addNotification("fresh", terminal: pane, active: false, body: "Tests passed")
    try await waitUntil("the fresh row's alert") { sink.alerts.count == 1 }
    let alert = try XCTUnwrap(sink.alerts.first)
    XCTAssertEqual(alert.paneID, fixture.pane)
    XCTAssertEqual(alert.source, .notification)
    XCTAssertEqual(alert.kind, .blocked)
    XCTAssertEqual(alert.app, "Done")
    XCTAssertEqual(alert.message, "Tests passed")
  }

  func testAnUnreadNotificationReturnsWhenAReleasedCoordinatorObservesAgain() async throws {
    let fixture = try await ProgramStatusFixture(isActive: false)
    defer { fixture.stop() }
    await fixture.owner.addNotification("waiting", terminal: fixture.pane.rawValue)
    try await waitUntil("the notification") { fixture.statuses.attentionItems.count == 1 }

    fixture.stop()
    fixture.coordinator.releasePaneStatus()
    XCTAssertTrue(fixture.statuses.attentionItems.isEmpty)
    fixture.coordinator.observeNotifications(
      service: ServerActivityService(
        client: .init(transport: fixture.owner), owner: fixture.owner.identity),
      ownerID: fixture.owner.identity.serverID, workspaceStore: fixture.runtime.workspaceStore,
      isDisplayed: { true })

    try await waitUntil("the same notification") { fixture.statuses.attentionItems.count == 1 }
  }
}
