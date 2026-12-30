import AppKit
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage
import SwiftUI
import XCTest

/// The sharing rows of Settings → Servers and the Link a Device sheet, against a stand-in server.
@MainActor
final class NetworkAccessTests: SettingsViewTestCase {
  private let pasteboard = NSPasteboard.withUniqueName()

  func testSwitchShowsTheAddressesAndDevicesOnlyWhileOn() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let stub = NetworkStub(.init())
    let page = try await serversPage(stub)
    try await waitFor { element(page, "servers.network.allow") != nil }
    XCTAssertEqual(isOn(element(page, "servers.network.allow")), false)
    XCTAssertNil(element(page, "servers.devices.pair"))
    XCTAssertFalse(texts(page).contains("10.0.10.10"))

    press(element(page, "servers.network.allow"))
    try await waitFor { element(page, "servers.devices.pair") != nil }
    XCTAssertEqual(isOn(element(page, "servers.network.allow")), true)
    for text in ["Local network", "10.0.10.10", "VPN", "100.90.1.2"] {
      XCTAssertTrue(texts(page).contains(text), text)
    }

    press(element(page, "servers.network.allow"))
    try await waitFor { element(page, "servers.devices.pair") == nil }
    XCTAssertFalse(texts(page).contains("10.0.10.10"))
    let calls = await stub.calls
    XCTAssertEqual(
      calls.filter { $0.hasPrefix("network.setEnabled") },
      ["network.setEnabled true", "network.setEnabled false"])
  }

  func testClosingSettingsStopsReadingTheServer() async throws {
    let stub = NetworkStub(.init())
    let controller = SettingsWindowController(configuration: owner, remoteServers: servers(stub))
    controller.present(showsServers: true)
    try await waitFor { await stub.calls.contains("network.read") }
    try await waitFor { await stub.waits == 1 }
    controller.close()
    try await waitFor { await stub.waits == 0 }
    let reads = await stub.calls.count
    await stub.change { _ in }
    try await Task.sleep(for: .milliseconds(50))
    let later = await stub.calls.count
    XCTAssertEqual(later, reads)
  }

  func testAServerWithoutNetworkConnectionsShowsNothingNew() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = NetworkStub.World()
    world.methods = ["servers.list"]
    let stub = NetworkStub(world)
    let page = try await serversPage(stub)
    try await waitFor { await stub.handshakes > 0 }
    try await Task.sleep(for: .milliseconds(5))
    page.window.layoutIfNeeded()
    XCTAssertNil(element(page, "servers.network.allow"))
    XCTAssertNil(element(page, "servers.devices.pair"))
    let calls = await stub.calls
    XCTAssertEqual(calls, [])
  }

  func testFailedSaveKeepsTheSwitchBusyThenPutsItBackWithAReason() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    for (enabled, reason) in [
      (false, "ibùdó could not turn this on. Try again."),
      (true, "ibùdó could not turn this off. Try again."),
    ] {
      var world = NetworkStub.World()
      world.enabled = enabled
      world.failures = ["network.setEnabled": "network_unavailable"]
      world.held = ["network.setEnabled"]
      let stub = NetworkStub(world)
      let page = try await serversPage(stub)
      try await waitFor { element(page, "servers.network.allow") != nil }

      press(element(page, "servers.network.allow"))
      try await waitFor {
        element(page, "servers.network.allow")?.isAccessibilityEnabled?() == false
      }
      XCTAssertEqual(isOn(element(page, "servers.network.allow")), !enabled)
      XCTAssertFalse(texts(page).contains(reason))

      await stub.release("network.setEnabled")
      try await waitFor { texts(page).contains(reason) }
      XCTAssertEqual(isOn(element(page, "servers.network.allow")), enabled)
      XCTAssertEqual(element(page, "servers.network.allow")?.isAccessibilityEnabled?(), true)
      page.window.close()
    }
  }

  func testATakenPortLeavesTheSwitchOnAndNamesThePort() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = NetworkStub.World()
    world.enabled = true
    world.error = "port_in_use"
    let page = try await serversPage(NetworkStub(world))
    try await waitFor {
      texts(page).contains("Another app is using port 2704. Turn this off and on to try again.")
    }
    XCTAssertEqual(isOn(element(page, "servers.network.allow")), true)
  }

  func testDeviceRowsSayWhereADeviceIsOrWhenItWasSeen() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = NetworkStub.World()
    world.enabled = true
    world.devices = [
      .init(id: "1", name: "book", connected: true, route: "lan"),
      .init(id: "2", name: "studio", lastSeenAt: "2026-12-29T23:00:00Z"),
      .init(id: "3", name: "pro"),
      .init(id: "4", name: "air", lastSeenAt: "2026-12-30T01:00:00Z"),
      .init(id: "5", name: "new", connected: true, route: "relay"),
    ]
    let page = try await serversPage(NetworkStub(world))
    try await waitFor { element(page, "servers.devices.pair") != nil }
    let shown = texts(page)
    for text in [
      "book", "Connected · Local network", "Last seen 2 hours ago", "Not connected yet",
      "Last seen 1 second ago", "Connected",
    ] {
      XCTAssertTrue(shown.contains(text), "\(text) in \(shown)")
    }
  }

  func testRemovingADeviceAsksFirstAndWorksWhileOff() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = NetworkStub.World()
    world.devices = [.init(id: "1", name: "book")]
    let stub = NetworkStub(world)
    let page = try await serversPage(stub)
    page.window.orderFront(nil)
    try await waitFor { element(page, "servers.devices.remove") != nil }
    XCTAssertEqual(element(page, "servers.devices.remove")?.accessibilityLabel?(), "Remove book")
    XCTAssertNil(element(page, "servers.devices.pair"))

    for answer in ["Cancel", "Remove"] {
      press(element(page, "servers.devices.remove"))
      try await waitFor { page.window.attachedSheet != nil }
      let alert = try XCTUnwrap(page.window.attachedSheet?.contentView)
      let shown = texts(in: alert)
      XCTAssertTrue(shown.contains("Remove book?"), "\(shown)")
      let question =
        "It can no longer open this Mac over the network, and needs a new code to come back. "
        + "If it can log in over SSH, it still can."
      XCTAssertTrue(shown.contains(question), "\(shown)")
      let asked = await stub.calls
      XCTAssertFalse(asked.contains("network.removeDevice 1"))
      let button = accessibilityTree(alert).compactMap { $0 as? NSButton }.first {
        $0.title == answer
      }
      try XCTUnwrap(button).performClick(nil)
      try await waitFor { page.window.attachedSheet == nil }
    }
    try await waitFor { element(page, "servers.devices.remove") == nil }
    let calls = await stub.calls
    XCTAssertEqual(
      calls.filter { $0.hasPrefix("network.removeDevice") }, ["network.removeDevice 1"])
  }

  func testAFailedRemovalIsReported() async throws {
    var world = NetworkStub.World()
    world.enabled = true
    world.devices = [.init(id: "1", name: "book")]
    world.failures = ["network.removeDevice": "network_unavailable"]
    let runtime = try await runtime(NetworkStub(world))
    runtime.remove(try XCTUnwrap(runtime.state?.devices.first))
    try await waitFor { runtime.removalFailure != nil }
    XCTAssertEqual(runtime.removalFailure, "ibùdó could not remove book. Try again.")
  }

  func testADeviceHasPairedWhenItIsNewOrPairedAgain() {
    let known = ["1": "2026-12-29T10:00:00Z"]
    func paired(_ devices: [String: String]) -> Bool {
      NetworkAccessRuntime.hasPaired(known: known, devices: devices)
    }
    XCTAssertTrue(paired(["1": "2026-12-29T10:00:00Z", "2": "2026-12-30T01:00:00Z"]))
    XCTAssertTrue(paired(["1": "2026-12-30T01:00:00Z"]))
    XCTAssertFalse(paired(known))
    XCTAssertFalse(paired([:]))
  }

  func testTheSheetClosesByItselfWhenADevicePairs() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = NetworkStub.World()
    world.enabled = true
    let stub = NetworkStub(world)
    let page = try await serversPage(stub)
    page.window.orderFront(nil)
    try await waitFor { element(page, "servers.devices.pair") != nil }

    press(element(page, "servers.devices.pair"))
    try await waitFor {
      guard let sheet = page.window.attachedSheet?.contentView else { return false }
      return element(in: sheet, "servers.pair.code") != nil
    }
    await stub.change {
      $0.pairingExpiresAt = nil
      $0.devices = [.init(id: "2", name: "book", connected: true, route: "lan")]
    }
    try await waitFor { page.window.attachedSheet == nil }
    try await waitFor { texts(page).contains("book") }
    let calls = await stub.calls
    XCTAssertFalse(calls.contains("network.cancelPairing"))
  }

  func testTheSheetShowsTheCodeAndCountsDownForVoiceOverOncePerMinute() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let stub = NetworkStub(.sharing)
    let runtime = try await runtime(stub)
    runtime.openPairing()
    let sheet = host(PairDeviceSheet(runtime: runtime), width: 440)
    try await waitFor { element(sheet, "servers.pair.code") != nil }

    // VoiceOver reads a static text's value, which is where SwiftUI puts its label.
    XCTAssertEqual(text(element(sheet, "servers.pair.code")), "Code: K 7 Q F, 3 M X D, 9 H T R")
    XCTAssertEqual(text(element(sheet, "servers.pair.timeLeft")), "Works once, 10 minutes left")
    let shownCode = try XCTUnwrap(code(of: runtime))
    XCTAssertEqual(runtime.secondsLeft(for: shownCode), 9 * 60 + 42)
    for (seconds, spoken) in [
      (600, "10 minutes left"), (61, "2 minutes left"), (60, "1 minute left"),
      (59, "less than a minute left"),
    ] {
      XCTAssertEqual(PairDeviceSheet.spokenTimeLeft(seconds), spoken)
    }

    runtime.now = { Self.date("2026-12-30T01:09:41Z") }
    XCTAssertEqual(runtime.secondsLeft(for: shownCode), 1)
    runtime.now = { Self.date("2026-12-30T01:09:42Z") }
    XCTAssertNil(runtime.secondsLeft(for: shownCode))
  }

  func testCopyLinkFollowsThePickedAddress() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let runtime = try await runtime(NetworkStub(.sharing))
    runtime.openPairing()
    let sheet = host(PairDeviceSheet(runtime: runtime), width: 440)
    try await waitFor { element(sheet, "servers.pair.copy") != nil }
    for (picked, shown, kind) in [
      (nil, "10.0.10.10", "Local network"), ("100.90.1.2", "100.90.1.2", "VPN"),
      ("10.9.9.9", "10.0.10.10", "Local network"),
    ] {
      if let picked { runtime.pickAddress(picked) }
      try await waitFor { text(element(sheet, "servers.pair.address")) == "\(shown), \(kind)" }
      press(element(sheet, "servers.pair.copy"))
      XCTAssertEqual(
        pasteboard.string(forType: .string), "ibudo://pair?address=\(shown)&code=K7QF3MXD9HTR")
    }
  }

  func testAnAddressThatChangesWithoutAReportIsReplaced() async throws {
    let stub = NetworkStub(.sharing)
    let runtime = try await runtime(stub)
    runtime.openPairing()
    try await waitFor { code(of: runtime) != nil && runtime.state?.pairing != nil }
    let code = try XCTUnwrap(code(of: runtime))
    XCTAssertEqual(runtime.address(for: code), "10.0.10.10")

    await stub.moveToAnotherNetwork(address: "172.20.10.4")
    try await waitFor { runtime.address(for: code) == "172.20.10.4" }
  }

  func testAnExpiredCodeOffersANewOne() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let stub = NetworkStub(.sharing)
    let runtime = try await runtime(stub)
    runtime.now = { Self.date("2026-12-30T01:10:00Z") }
    runtime.openPairing()
    let sheet = host(PairDeviceSheet(runtime: runtime), width: 440)
    try await waitFor { texts(sheet).contains("This code has expired.") }
    XCTAssertNil(element(sheet, "servers.pair.code"))
    try await waitFor { runtime.state?.pairing != nil }

    // The server drops an expired code too; that is not the same as a code used up.
    await stub.change { $0.pairingExpiresAt = nil }
    try await waitFor { runtime.state?.pairing == nil }
    XCTAssertTrue(texts(sheet).contains("This code has expired."))

    runtime.now = { Self.date("2026-12-30T01:00:00Z") }
    press(element(sheet, "servers.pair.new"))
    try await waitFor { element(sheet, "servers.pair.code") != nil }
  }

  func testACodeThatIsGoneUnusedNoLongerWorks() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    // Cancelled, and replaced by another code.
    for expiry in [nil, "2026-12-30T01:09:59Z"] {
      let stub = NetworkStub(.sharing)
      let runtime = try await runtime(stub)
      runtime.openPairing()
      let sheet = host(PairDeviceSheet(runtime: runtime), width: 440)
      try await waitFor { element(sheet, "servers.pair.code") != nil }

      await stub.change { $0.pairingExpiresAt = expiry }
      try await waitFor { texts(sheet).contains("This code no longer works.") }
      XCTAssertNotNil(element(sheet, "servers.pair.new"))
      press(element(sheet, "servers.pair.done"))
      XCTAssertNil(runtime.pairing)
      let calls = await stub.calls
      XCTAssertFalse(calls.contains("network.cancelPairing"))
    }
  }

  func testDoneCancelsACodeThatWasNotUsed() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let stub = NetworkStub(.sharing)
    let runtime = try await runtime(stub)
    runtime.openPairing()
    let sheet = host(PairDeviceSheet(runtime: runtime), width: 440)
    try await waitFor { element(sheet, "servers.pair.code") != nil }
    press(element(sheet, "servers.pair.done"))
    XCTAssertNil(runtime.pairing)
    try await waitFor { await stub.calls.contains("network.cancelPairing") }
  }

  func testClosingWhileTheCodeIsBeingMadeStillCancelsIt() async throws {
    var world = NetworkStub.World.sharing
    world.held = ["network.startPairing"]
    let stub = NetworkStub(world)
    let runtime = try await runtime(stub)
    runtime.openPairing()
    try await waitFor { await stub.calls.contains("network.startPairing") }
    runtime.closePairing()
    try await waitFor { await stub.calls.contains("network.cancelPairing") }
    // The server makes the code after that first cancel, so it is cancelled again.
    await stub.release("network.startPairing")
    try await waitFor {
      await stub.calls.filter { $0 == "network.cancelPairing" }.count == 2
    }
    XCTAssertNil(runtime.pairing)
  }

  func testALateCodeDoesNotReachASheetOpenedAgain() async throws {
    var world = NetworkStub.World.sharing
    world.held = ["network.startPairing 1"]
    let stub = NetworkStub(world)
    let runtime = try await runtime(stub)
    runtime.openPairing()
    try await waitFor { await stub.calls.contains("network.startPairing") }
    runtime.closePairing()
    try await waitFor { await stub.calls.contains("network.cancelPairing") }
    runtime.openPairing()
    try await waitFor { code(of: runtime)?.code == "SECNDSECNDSE" }

    await stub.release("network.startPairing 1")
    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(2))
      XCTAssertEqual(code(of: runtime)?.code, "SECNDSECNDSE")
    }
  }

  func testARefusedCodeSaysWhyInTheSheet() async throws {
    for (failure, reason) in [
      ("network_off", "Allow connections over the network is off."),
      ("port_in_use", "Another app is using port 2704."),
      ("network_unavailable", "ibùdó could not make a code. Try again."),
    ] {
      var world = NetworkStub.World.sharing
      world.failures = ["network.startPairing": failure]
      let runtime = try await runtime(NetworkStub(world))
      runtime.openPairing()
      try await waitFor {
        if case .failed = runtime.pairing?.step { true } else { false }
      }
      guard case .failed(let shown) = runtime.pairing?.step else { return XCTFail(failure) }
      XCTAssertEqual(shown, reason)
    }
  }

  func testFitsTheSmallestWidthAtALargeInterfaceFont() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try await assertAsync(
      true, await owner.save(.uiFontSize, value: "20", expected: try owner.source()))
    var world = NetworkStub.World.sharing
    world.devices = [
      .init(id: "1", name: "A device with a very long name indeed", connected: true, route: "lan")
    ]
    let page = try await serversPage(NetworkStub(world), width: IbudoTheme.scaled(470))
    try await waitFor { element(page, "servers.devices.pair") != nil }
    let sheetRuntime = try await runtime(NetworkStub(.sharing))
    sheetRuntime.openPairing()
    let sheet = host(PairDeviceSheet(runtime: sheetRuntime), width: 440)
    try await waitFor { element(sheet, "servers.pair.code") != nil }
    sheet.window.setContentSize(sheet.view.fittingSize)
    sheet.window.layoutIfNeeded()

    // Not the switch: its accessibility stand-in is laid out off the card.
    for (hosted, identifiers) in [
      (page, ["servers.network.address", "servers.devices.remove", "servers.devices.pair"]),
      (sheet, ["servers.pair.code", "servers.pair.timeLeft", "servers.pair.done"]),
    ] {
      let content = hosted.window.convertToScreen(try XCTUnwrap(hosted.window.contentView).frame)
      for identifier in identifiers {
        let frame = try XCTUnwrap(element(hosted, identifier)?.accessibilityFrame?(), identifier)
        XCTAssertGreaterThanOrEqual(frame.minX, content.minX, identifier)
        XCTAssertLessThanOrEqual(frame.maxX, content.maxX, identifier)
      }
    }
  }

  /// The real Servers page, which reads and watches the server by itself.
  private func serversPage(_ stub: NetworkStub, width: CGFloat = 700) async throws -> Page {
    let servers = servers(stub)
    return host(
      SettingsForm { ServersSettingsView(runtime: servers, showsAddServer: .constant(false)) },
      width: width)
  }

  private func servers(_ stub: NetworkStub) -> RemoteServersRuntime {
    let servers = RemoteServersRuntime(client: .init(transport: stub), pasteboard: pasteboard)
    servers.networkAccess.now = { Self.date("2026-12-30T01:00:00Z") }
    return servers
  }

  /// The state without the page, watched as the page would.
  private func runtime(_ stub: NetworkStub) async throws -> NetworkAccessRuntime {
    let runtime = servers(stub).networkAccess
    let observer = Task { await runtime.observe() }
    addTeardownBlock { observer.cancel() }
    try await waitFor { runtime.state != nil }
    return runtime
  }

  private static func date(_ text: String) -> Date {
    ISO8601Timestamp.date(from: text)!
  }

  private func code(of runtime: NetworkAccessRuntime) -> NetworkPairingCode? {
    if case .code(let code) = runtime.pairing?.step { code } else { nil }
  }

  private func isOn(_ element: AnyObject?) -> Bool? {
    let selector = NSSelectorFromString("accessibilityValue")
    let value = (element as? NSObject)?.perform(selector)?.takeUnretainedValue()
    return (value as? NSNumber)?.boolValue
  }
}

/// The `network.*` methods of an owner's server.
private actor NetworkStub: ServerServiceTransport {
  struct Device: Sendable {
    var id: String
    var name: String
    var lastSeenAt: String?
    var connected = false
    var route: String?
  }

  struct World: Sendable {
    var methods = ["network.read"]
    var enabled = false
    var error: String?
    var devices: [Device] = []
    var pairingExpiresAt: String?
    var address = "10.0.10.10"
    /// Error codes by method.
    var failures: [String: String] = [:]
    /// Methods that do not answer until released. "method 1" holds only the first call.
    var held: Set<String> = []

    static var sharing: World {
      var world = World()
      world.enabled = true
      return world
    }
  }

  private var world: World
  private var revision = 1
  private var hasMoved = false
  private(set) var handshakes = 0
  private(set) var calls: [String] = []
  /// How many `changes.wait` are waiting.
  private(set) var waits = 0

  init(_ world: World) { self.world = world }

  func change(_ edit: @Sendable (inout World) -> Void) {
    edit(&world)
    revision += 1
  }

  /// The server reports no change for this, so the wait in progress only runs out.
  func moveToAnotherNetwork(address: String) {
    world.address = address
    hasMoved = true
  }

  func release(_ method: String) { world.held.remove(method) }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(outer["service"] as? [String: Any])
    let payload = try XCTUnwrap(service["payload"] as? [String: Any])
    let method = try XCTUnwrap(service["method"] as? String)
    switch method {
    case "server.info": handshakes += 1
    case "changes.wait":
      XCTAssertEqual(payload["domains"] as? [String], ["network"])
      let after = try XCTUnwrap(payload["after"] as? NSNumber).intValue
      waits += 1
      defer { waits -= 1 }
      while revision <= after, !hasMoved { try await Task.sleep(for: .milliseconds(2)) }
    case "network.setEnabled": calls.append("\(method) \(payload["enabled"] as? Bool == true)")
    case "network.removeDevice": calls.append("\(method) \(payload["id"] as? String ?? "")")
    default: calls.append(method)
    }
    let call = calls.count { $0 == method }
    while world.held.contains(method) || world.held.contains("\(method) \(call)") {
      try await Task.sleep(for: .milliseconds(2))
    }

    var reply: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(service["id"]),
      "identity": ["serverID": "local", "epoch": "process"],
    ]
    if let code = world.failures[method] {
      reply["error"] = ["code": code, "message": code]
    } else {
      switch method {
      case "server.info":
        reply["result"] = [
          "hostname": "mini", "home": "/home", "os": "darwin", "methods": world.methods,
        ]
      case "network.read":
        hasMoved = false
        reply["result"] = state()
      case "network.setEnabled":
        let enabled = payload["enabled"] as? Bool == true
        change { $0.enabled = enabled }
        reply["result"] = [String: String]()
      case "network.startPairing":
        change { $0.pairingExpiresAt = "2026-12-30T01:09:42Z" }
        reply["result"] = [
          "code": call > 1 ? "SECNDSECNDSE" : "K7QF3MXD9HTR", "address": "10.0.10.10",
          "expiresAt": "2026-12-30T01:09:42Z",
        ]
      case "network.cancelPairing":
        change { $0.pairingExpiresAt = nil }
        reply["result"] = [String: String]()
      case "network.removeDevice":
        let id = payload["id"] as? String
        change { $0.devices.removeAll { $0.id == id } }
        reply["result"] = [String: String]()
      case "changes.wait": reply["result"] = [String: String]()
      default:
        XCTFail("Unexpected method \(method)")
      }
    }
    reply["revision"] = revision
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }

  private func state() -> [String: Any] {
    var state: [String: Any] = [
      "enabled": world.enabled, "listening": world.enabled && world.error == nil, "port": 2704,
      "addresses": [
        ["address": world.address, "kind": "lan"], ["address": "100.90.1.2", "kind": "vpn"],
      ],
      "devices": world.devices.map { device in
        var row: [String: Any] = [
          "id": device.id, "name": device.name, "deviceKind": "laptop",
          "addedAt": "2026-12-29T10:00:00Z", "connected": device.connected,
        ]
        row["lastSeenAt"] = device.lastSeenAt
        row["route"] = device.route
        return row
      },
    ]
    state["error"] = world.error
    if let expiresAt = world.pairingExpiresAt { state["pairing"] = ["expiresAt": expiresAt] }
    return state
  }
}
