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
        port: 4000, endpoints: [LocalPortEndpoint(address: "127.0.0.1")]))
    XCTAssertEqual(actions, 0)
    XCTAssertEqual(
      controller.actionMessage, "This listener is no longer available. Refresh and try again.")
  }

  func testFailedRefreshKeepsUsableRowsForTheSameHostOnly() async throws {
    var result = snapshot(host: host("owner"))
    var copies = 0
    let controller = PortsPanelController(
      scan: { result },
      copyURL: { _ in
        copies += 1
        return true
      },
      routeURL: { url, _ in .relayed(url) })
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

    result = snapshot(target: target("first"))
    await controller.refresh()
    result = LocalPortSnapshot(status: .unavailable, target: target("first"))
    await controller.refresh()
    XCTAssertEqual(controller.snapshot.listeners.count, 1)
    result = LocalPortSnapshot(status: .unavailable, target: target("second"))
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

  func testReopeningDuringAScanShowsTheNewScan() async {
    var scans: [CheckedContinuation<LocalPortSnapshot, Never>] = []
    let controller = PortsPanelController(scan: {
      await withCheckedContinuation { scans.append($0) }
    })
    let closed = Task { await controller.refresh() }
    while scans.count < 1 { await Task.yield() }
    let reopened = Task { await controller.refresh() }
    while scans.count < 2 { await Task.yield() }
    closed.cancel()
    scans[0].resume(returning: snapshot(pid: 1))
    await closed.value
    XCTAssertTrue(controller.isRefreshing)
    scans[1].resume(returning: snapshot(pid: 2))
    await reopened.value
    XCTAssertFalse(controller.isRefreshing)
    XCTAssertEqual(controller.snapshot.listeners.map(\.pid), [2])
  }

  func testPortsModeUsesRuntimeVisibilityAndClosesOnReselection() throws {
    let descriptor = try XCTUnwrap(
      RightSidebarModeDescriptor.defaultModes.first { $0.id == .ports })
    XCTAssertTrue(descriptor.closesWhenReselected)
    let state = RightSidebarPresentationState(activeMode: .ports, isVisible: true)
    XCTAssertEqual(state.presentedMode, .ports)
    XCTAssertNil(RightSidebarPresentationState(activeMode: .ports, isVisible: false).presentedMode)
  }

  private func snapshot(
    pid: Int = 123, address: String = "127.0.0.1", host: PortHost? = nil,
    target: PortScanTarget? = nil
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(
      status: .ready,
      listeners: [
        LocalPortListener(
          port: 3000, pid: pid, command: "node",
          endpoints: [LocalPortEndpoint(address: address)])
      ], host: host, target: target)
  }

  private func target(_ paneID: String) -> PortScanTarget {
    PortScanTarget(
      paneID: PaneContentID(paneID), hostName: "build box", resource: nil, connected: true,
      sessionID: nil)
  }

  private func host(_ serverID: String) -> PortHost {
    PortHost(
      identity: ServerIdentity(serverID: serverID, epoch: "one"), name: "Mac A", isLocal: false)
  }

  func testAnotherHostsPortNeverOpensAsThisMacsLocalhost() async throws {
    for (listed, route) in [
      (snapshot(host: host("remote")), RelayedURL.notNeeded),
      (snapshot(host: host("remote")), .failed),
      (snapshot(target: target("ssh")), .notNeeded),
      (snapshot(target: target("ssh")), .failed),
    ] {
      var actions = 0
      let controller = PortsPanelController(
        scan: { listed },
        copyURL: { _ in
          actions += 1
          return true
        },
        openURL: { _ in
          actions += 1
          return true
        },
        routeURL: { _, _ in route })
      await controller.refresh()
      let row = try XCTUnwrap(controller.snapshot.listeners.first)
      controller.perform(.copyURL, listener: row)
      controller.perform(.openInSystemBrowser, listener: row)
      XCTAssertEqual(actions, 0)
    }
  }

  func testRemoteHostCopiesAndOpensTheRoutedURL() async throws {
    let remote = snapshot(target: target("ssh"))
    var copied: [String] = []
    var opened: [URL] = []
    var routedTargets: [PortScanTarget?] = []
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
      routeURL: { url, target in
        routedTargets.append(target)
        return url.relayed(toLocalPort: 49_999).map(RelayedURL.relayed) ?? .failed
      })
    await controller.refresh()
    let row = try XCTUnwrap(controller.snapshot.listeners.first)
    controller.perform(.copyURL, listener: row)
    controller.perform(.openInSystemBrowser, listener: row)
    XCTAssertEqual(copied, ["http://127.0.0.1:49999"])
    XCTAssertEqual(opened.map(\.absoluteString), copied)
    XCTAssertEqual(routedTargets, [target("ssh"), target("ssh")])
  }

  func testAListenerOffLoopbackIsDisabledForAnotherHostOnly() async throws {
    var result = snapshot(address: "192.168.1.4", host: host("remote"))
    let controller = PortsPanelController(scan: { result })
    await controller.refresh()
    var row = try XCTUnwrap(controller.snapshot.listeners.first)
    XCTAssertNil(controller.url(for: row))

    result = snapshot(
      address: "192.168.1.4",
      host: PortHost(
        identity: ServerIdentity(serverID: "owner", epoch: "one"), name: "mini", isLocal: true))
    await controller.refresh()
    row = try XCTUnwrap(controller.snapshot.listeners.first)
    XCTAssertEqual(controller.url(for: row)?.absoluteString, "http://192.168.1.4:3000")
  }

  func testHeaderNamesTheListedHost() async {
    var result = LocalPortSnapshot(status: .unavailable)
    let controller = PortsPanelController(scan: { result })
    XCTAssertEqual(controller.hostLabel, "TCP listeners")
    for (listed, label) in [
      (snapshot(target: target("ssh")), "build box · TCP listeners"),
      (snapshot(host: host("remote")), "Mac A · TCP listeners"),
      (
        snapshot(
          host: PortHost(
            identity: ServerIdentity(serverID: "owner", epoch: "one"), name: "mini", isLocal: true)),
        "This Mac · TCP listeners"
      ),
    ] {
      result = listed
      await controller.refresh()
      XCTAssertEqual(controller.hostLabel, label)
    }
  }
}
