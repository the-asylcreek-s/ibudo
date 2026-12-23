import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class PortsPanelControllerTests: XCTestCase {
  func testEveryRefreshUpdatesRows() async {
    var calls = 0
    let snapshot = snapshot()
    let controller = PortsPanelController(scan: {
      calls += 1
      return snapshot
    })
    await controller.refresh()
    await controller.refresh()
    XCTAssertEqual(calls, 2)
    XCTAssertEqual(controller.snapshot.listeners.count, 1)
    XCTAssertFalse(controller.isRefreshing)
  }

  func testClickOpensTheListedPortWithoutScanningAndMatchesARestartedServer() async throws {
    var calls = 0
    var copies: [String] = []
    let controller = PortsPanelController(
      scan: {
        calls += 1
        return self.snapshot(pid: calls)
      },
      copyURL: {
        copies.append($0)
        return true
      })
    await controller.refresh()
    let listedBeforeRestart = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.copyURL, listener: listedBeforeRestart)
    XCTAssertEqual(calls, 1)
    await controller.refresh()
    controller.perform(.copyURL, listener: listedBeforeRestart)
    XCTAssertEqual(copies, ["http://127.0.0.1:3000", "http://127.0.0.1:3000"])
    XCTAssertEqual(calls, 2)
  }

  func testClickOnAPortNoLongerListedShowsTheMessage() async {
    var actions = 0
    let controller = PortsPanelController(
      scan: { self.snapshot() },
      openURL: { _ in
        actions += 1
        return true
      })
    await controller.refresh()
    controller.perform(
      .openInSystemBrowser,
      listener: LocalPortListener(
        port: 4000, endpoints: [LocalPortEndpoint(bindAddress: "127.0.0.1")]))
    XCTAssertEqual(actions, 0)
    XCTAssertEqual(
      controller.actionMessage, "This listener is no longer available. Refresh and try again.")
  }

  func testFailedRefreshKeepsUsableRowsForTheSameOwnerOnly() async throws {
    var result = snapshot(host: host("owner"))
    var copies = 0
    let controller = PortsPanelController(
      scan: { result },
      copyURL: { _ in
        copies += 1
        return true
      },
      routeURL: { $0 })
    await controller.refresh()
    result = LocalPortSnapshot(status: .unavailable)
    await controller.refresh()
    XCTAssertEqual(controller.snapshot.status, .unavailable)
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.copyURL, listener: row)
    XCTAssertEqual(copies, 1)
    result = LocalPortSnapshot(status: .unavailable, host: host("replacement"))
    await controller.refresh()
    XCTAssertTrue(controller.snapshot.listeners.isEmpty)
  }

  func testFreshActionsSurfacePasteboardAndOpenerFailures() async throws {
    let controller = PortsPanelController(scan: { self.snapshot() })
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.copyURL, listener: row)
    XCTAssertEqual(controller.actionMessage, "Could not copy the URL.")
    controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(controller.actionMessage, "Could not open the system browser.")
  }

  func testConcurrentRefreshesDoNotStartAnotherScan() async {
    var continuation: CheckedContinuation<LocalPortSnapshot, Never>?
    var calls = 0
    let controller = PortsPanelController(scan: {
      calls += 1
      return await withCheckedContinuation { continuation = $0 }
    })
    let pending = Task { await controller.refresh() }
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

  private func snapshot(pid: Int = 123, host: PortHost? = nil) -> LocalPortSnapshot {
    LocalPortSnapshot(
      status: .ready,
      listeners: [
        LocalPortListener(
          port: 3000, endpoints: [LocalPortEndpoint(bindAddress: "127.0.0.1")],
          process: LocalPortProcessMetadata(pid: pid, lsofCommandName: "node"))
      ], host: host)
  }

  private func host(_ serverID: String) -> PortHost {
    PortHost(
      identity: ServerIdentity(serverID: serverID, epoch: "one"), name: "Mac A", isLocal: false)
  }

  func testRemoteHostCannotCopyOrOpenViewerLocalhost() async throws {
    let remote = snapshot(host: host("remote"))
    var actions = 0
    let controller = PortsPanelController(
      scan: { remote },
      copyURL: { _ in
        actions += 1
        return true
      },
      openURL: { _ in
        actions += 1
        return true
      })
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.copyURL, listener: row)
    controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(actions, 0)
    XCTAssertFalse(controller.canUseListenerURLs)
    XCTAssertEqual(controller.hostLabel, "Mac A · TCP listeners")
  }

  func testRemoteHostCopiesAndOpensTheRoutedURL() async throws {
    let remote = snapshot(host: host("remote"))
    var copied: [String] = []
    var opened: [URL] = []
    let controller = PortsPanelController(
      scan: { remote },
      copyURL: {
        copied.append($0)
        return true
      },
      openURL: {
        opened.append($0)
        return true
      },
      routeURL: { $0.replacingPort(49_999) })
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    XCTAssertTrue(controller.canUseListenerURLs)
    controller.perform(.copyURL, listener: row)
    controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(copied.count, 1)
    XCTAssertEqual(opened.count, 1)
    XCTAssertEqual(opened.first?.port, 49_999)
    XCTAssertEqual(copied.first, opened.first?.absoluteString)
  }

  func testNilRouteRefusesWithTheAccessRouteMessage() async throws {
    let remote = snapshot(host: host("remote"))
    var actions = 0
    let controller = PortsPanelController(
      scan: { remote },
      copyURL: { _ in
        actions += 1
        return true
      },
      openURL: { _ in
        actions += 1
        return true
      },
      routeURL: { _ in nil })
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(actions, 0)
    XCTAssertEqual(
      controller.actionMessage, "Opening this host's ports requires a configured access route.")
  }
}
