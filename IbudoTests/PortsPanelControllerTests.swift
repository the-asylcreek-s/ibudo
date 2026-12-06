import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class PortsPanelControllerTests: XCTestCase {
  let date = Date(timeIntervalSince1970: 100)

  func testEveryActivationAndManualRefreshUpdatesRows() async {
    var calls: [LocalPortRefreshReason] = []
    let snapshot = snapshot()
    let controller = PortsPanelController(
      scan: { reason in
        calls.append(reason)
        return snapshot
      }, now: { self.date })
    await controller.activate()
    await controller.activate()
    XCTAssertEqual(calls, [.initial, .initial])
    await controller.refresh()
    XCTAssertEqual(calls, [.initial, .initial, .manual])
    XCTAssertEqual(controller.snapshot.listeners.count, 1)
    XCTAssertFalse(controller.isRefreshing)
  }

  func testExpiredRowsRefreshBeforeCopyAndDisappearedRowsDoNotOpen() async throws {
    var clock = date
    var calls = 0
    var copies: [String] = []
    var opens = 0
    let first = snapshot()
    let controller = PortsPanelController(
      scan: { _ in
        calls += 1
        return calls < 3
          ? self.snapshot(at: clock)
          : LocalPortSnapshot(
            status: .empty, freshness: LocalPortFreshness(refreshedAt: clock, staleAfter: 5))
      },
      copyURL: {
        copies.append($0)
        return true
      },
      openURL: { _ in
        opens += 1
        return true
      }, now: { clock })
    await controller.activate()
    let row = try XCTUnwrap(first.listeners.first)
    clock = date.addingTimeInterval(6)
    XCTAssertTrue(controller.isStale(at: clock))
    await controller.perform(.copyURL, listener: row)
    XCTAssertEqual(copies, ["http://127.0.0.1:3000"])
    XCTAssertEqual(calls, 2)
    clock = clock.addingTimeInterval(6)
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(opens, 0)
    XCTAssertEqual(calls, 3)
    XCTAssertNotNil(controller.actionMessage)
  }

  func testFailedRefreshKeepsRowsVisibleButCannotCopyOrOpen() async throws {
    let retained = snapshot()
    var calls = 0
    var actions = 0
    let controller = PortsPanelController(
      scan: { _ in
        calls += 1
        return calls == 1
          ? retained
          : LocalPortSnapshot(
            status: .failed, listeners: retained.listeners, freshness: retained.freshness)
      },
      copyURL: { _ in
        actions += 1
        return true
      },
      openURL: { _ in
        actions += 1
        return true
      }, now: { self.date })
    await controller.activate()
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    XCTAssertTrue(controller.isStale(at: date))
    await controller.perform(.copyURL, listener: row)
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(actions, 0)
    XCTAssertEqual(controller.snapshot.listeners.count, 1)
  }

  func testFreshActionsSurfacePasteboardAndOpenerFailures() async throws {
    let controller = PortsPanelController(scan: { _ in self.snapshot() }, now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    await controller.perform(.copyURL, listener: row)
    XCTAssertEqual(controller.actionMessage, "Could not copy the URL.")
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(controller.actionMessage, "Could not open the system browser.")
  }

  func testConcurrentRefreshesDoNotStartAnotherScan() async {
    var continuation: CheckedContinuation<LocalPortSnapshot, Never>?
    var calls = 0
    let controller = PortsPanelController(
      scan: { _ in
        calls += 1
        return await withCheckedContinuation { continuation = $0 }
      }, now: { self.date })
    let pending = Task { await controller.activate() }
    while continuation == nil { await Task.yield() }
    XCTAssertTrue(controller.isRefreshing)
    await controller.refresh()
    XCTAssertEqual(calls, 1)
    continuation?.resume(returning: snapshot())
    await pending.value
    XCTAssertFalse(controller.isRefreshing)
  }

  func testPortsModeUsesRuntimeVisibilityAndClosesOnReselection() throws {
    let descriptor = try XCTUnwrap(
      RightSidebarModeDescriptor.defaultModes.first { $0.id == .ports })
    XCTAssertTrue(descriptor.closesWhenReselected)
    let state = RightSidebarPresentationState(activeMode: .ports, isVisible: true)
    XCTAssertEqual(state.presentedMode, .ports)
    XCTAssertNil(RightSidebarPresentationState(activeMode: .ports, isVisible: false).presentedMode)
  }

  func testCopyConfirmationDisappearsAfterTwoSeconds() async throws {
    let controller = PortsPanelController(
      scan: { _ in self.snapshot() }, copyURL: { _ in true }, now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    await controller.perform(.copyURL, listener: row)
    XCTAssertEqual(controller.actionMessage, "URL copied.")
    try await Task.sleep(for: .milliseconds(2200))
    XCTAssertNil(controller.actionMessage)
  }

  func testCopyExpiryDoesNotClearNewerFailure() async throws {
    let controller = PortsPanelController(
      scan: { _ in self.snapshot() }, copyURL: { _ in true }, now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    await controller.perform(.copyURL, listener: row)
    await controller.perform(.openInSystemBrowser, listener: row)
    try await Task.sleep(for: .milliseconds(2200))
    XCTAssertEqual(controller.actionMessage, "Could not open the system browser.")
  }

  private func snapshot(at date: Date? = nil) -> LocalPortSnapshot {
    LocalPortSnapshot(
      status: .ready,
      listeners: [
        LocalPortListener(
          port: 3000, endpoints: [LocalPortEndpoint(bindAddress: "127.0.0.1")],
          process: LocalPortProcessMetadata(pid: 123, lsofCommandName: "node"))
      ], freshness: LocalPortFreshness(refreshedAt: date ?? self.date, staleAfter: 5))
  }

  func testRemoteHostCannotCopyOrOpenViewerLocalhost() async throws {
    let base = snapshot()
    let remote = LocalPortSnapshot(
      status: base.status, listeners: base.listeners,
      freshness: base.freshness,
      host: PortHost(
        identity: ServerIdentity(serverID: "remote", epoch: "one"), name: "Mac A", isLocal: false))
    var actions = 0
    let controller = PortsPanelController(
      scan: { _ in remote },
      copyURL: { _ in
        actions += 1
        return true
      },
      openURL: { _ in
        actions += 1
        return true
      },
      now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    await controller.perform(.copyURL, listener: row)
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(actions, 0)
    XCTAssertFalse(controller.canUseListenerURLs)
    XCTAssertEqual(controller.hostLabel, "Mac A · TCP listeners")
  }

  func testRemoteHostCopiesAndOpensTheRoutedURL() async throws {
    let base = snapshot()
    let remote = LocalPortSnapshot(
      status: base.status, listeners: base.listeners, freshness: base.freshness,
      host: PortHost(
        identity: ServerIdentity(serverID: "remote", epoch: "one"), name: "Mac A", isLocal: false))
    var copied: [String] = []
    var opened: [URL] = []
    let controller = PortsPanelController(
      scan: { _ in remote },
      copyURL: {
        copied.append($0)
        return true
      },
      openURL: {
        opened.append($0)
        return true
      },
      routeURL: { $0.replacingPort(49_999) },
      now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    XCTAssertTrue(controller.canUseListenerURLs)
    await controller.perform(.copyURL, listener: row)
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(copied.count, 1)
    XCTAssertEqual(opened.count, 1)
    XCTAssertEqual(opened.first?.port, 49_999)
    XCTAssertEqual(copied.first, opened.first?.absoluteString)
  }

  func testNilRouteRefusesWithTheAccessRouteMessage() async throws {
    let base = snapshot()
    let remote = LocalPortSnapshot(
      status: base.status, listeners: base.listeners, freshness: base.freshness,
      host: PortHost(
        identity: ServerIdentity(serverID: "remote", epoch: "one"), name: "Mac A", isLocal: false))
    var actions = 0
    let controller = PortsPanelController(
      scan: { _ in remote },
      copyURL: { _ in
        actions += 1
        return true
      },
      openURL: { _ in
        actions += 1
        return true
      },
      routeURL: { _ in nil },
      now: { self.date })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(actions, 0)
    XCTAssertEqual(
      controller.actionMessage, "Opening this host's ports requires a configured access route.")
  }

  func testActionDoesNotCrossAnOwnerEpochChangeDuringRefresh() async throws {
    var clock = date
    var epoch = "old"
    var opens = 0
    let controller = PortsPanelController(
      scan: { _ in
        let base = self.snapshot(at: clock)
        return LocalPortSnapshot(
          status: base.status, listeners: base.listeners,
          freshness: base.freshness,
          host: PortHost(
            identity: ServerIdentity(serverID: "same-installation", epoch: epoch),
            name: "This Mac", isLocal: true))
      },
      openURL: { _ in
        opens += 1
        return true
      }, now: { clock })
    await controller.activate()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    clock = clock.addingTimeInterval(6)
    epoch = "replacement"
    await controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(opens, 0)
  }
}
