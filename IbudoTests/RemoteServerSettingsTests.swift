import AppKit
import IbudoAppShell
import IbudoCore
import IbudoServices
import SwiftUI
import XCTest

/// Adding servers, their routes and the SSH route on the Mac that connects, against a stand-in
/// server.
@MainActor
final class RemoteServerSettingsTests: SettingsViewTestCase {
  private typealias Server = ServersStub.Server
  private typealias Call = ServersStub.Call

  func testAPastedLinkFillsBothFieldsAndAddSendsThem() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let stub = ServersStub(.init())
    let presented = try await present(stub) { AddRemoteServerSheet(runtime: $0) }
    XCTAssertEqual(isEnabled(presented.sheet, "servers.sheet.submit"), false)

    try type("ibudo://pair?address=mini.local&code=k7qf3mxd9htr", into: 1, of: presented.sheet)
    try await waitFor { fields(presented.sheet).map(\.stringValue).first == "mini.local" }
    XCTAssertEqual(
      fields(presented.sheet).map(\.stringValue), ["mini.local", "K7QF-3MXD-9HTR", ""])
    try await waitFor { isEnabled(presented.sheet, "servers.sheet.submit") == true }

    press(element(in: presented.sheet, "servers.sheet.submit"))
    try await waitFor { presented.page.window.attachedSheet == nil }
    let calls = await stub.calls
    XCTAssertEqual(
      calls, [Call("servers.add", ["address": "mini.local", "code": "K7QF-3MXD-9HTR"])])
  }

  func testAWrongCodeMarksThePairStepAndKeepsTheFieldsUntilOneIsEdited() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = ServersStub.World()
    world.failures = ["servers.add": .init(code: "wrong_code", phase: "pair")]
    let presented = try await present(ServersStub(world)) { AddRemoteServerSheet(runtime: $0) }
    try type("mini.local", into: 0, of: presented.sheet)
    try type("k7qf3mxd9htr", into: 1, of: presented.sheet)
    try await waitFor { isEnabled(presented.sheet, "servers.sheet.submit") == true }
    press(element(in: presented.sheet, "servers.sheet.submit"))

    try await waitFor { texts(in: presented.sheet).contains("That code is not right.") }
    XCTAssertEqual(step("Connect", in: presented.sheet), "Complete")
    XCTAssertEqual(step("Pair", in: presented.sheet), "Failed")
    XCTAssertEqual(
      fields(presented.sheet).map(\.stringValue), ["mini.local", "K7QF-3MXD-9HTR", ""])

    try type("k7qf3mxd9hts", into: 1, of: presented.sheet)
    try await waitFor { !texts(in: presented.sheet).contains("That code is not right.") }
  }

  func testTheSSHWayStillSendsTheProfileAndHasItsOwnSteps() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = ServersStub.World()
    world.failures = ["servers.add": .init(code: "server_not_running", phase: "findServer")]
    let stub = ServersStub(world)
    let presented = try await present(stub) {
      AddRemoteServerSheet(runtime: $0, chosenProfile: ServersStub.profileID)
    }
    press(try XCTUnwrap(button("SSH profile", in: presented.sheet)))
    try await waitFor { element(in: presented.sheet, "servers.add.profile") != nil }
    try await waitFor { isEnabled(presented.sheet, "servers.sheet.submit") == true }
    press(element(in: presented.sheet, "servers.sheet.submit"))

    try await waitFor { step("Find server", in: presented.sheet) == "Failed" }
    XCTAssertFalse(texts(in: presented.sheet).contains("Pair"))
    let calls = await stub.calls
    XCTAssertEqual(
      calls, [Call("servers.add", ["profileID": ServersStub.profileID.uuidString])])
  }

  func testAnOlderServerOffersOnlyTheSSHWay() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let presented = try await present(ServersStub(.init())) { AddRemoteServerSheet(runtime: $0) }
    XCTAssertNotNil(element(in: presented.sheet, "servers.add.way"))
    await presented.runtime.networkAccess.observe()
    try await waitFor { element(in: presented.sheet, "servers.add.way") == nil }
    try await waitFor { element(in: presented.sheet, "servers.add.profile") != nil }
  }

  func testEveryNewCodeHasItsOwnTextAndSomeDependOnWhereTheyAreRead() {
    let unknown = RemoteServerExplanation(code: "something_new").message
    for code in [
      "network_unreachable", "wrong_code", "code_expired", "not_paired", "public_address",
      "last_route", "network_unavailable", "name_too_long",
    ] {
      XCTAssertNotEqual(RemoteServerExplanation(code: code).message, unknown, code)
    }
    for (code, context) in [
      ("identity_mismatch", RemoteServerExplanation.Context.sshRoute),
      ("identity_mismatch", .addByCode),
      ("duplicate_server", .sshRoute),
      ("duplicate_server", .addByCode),
      ("invalid_request", .addByCode),
      ("network_unreachable", .addByCode),
    ] {
      XCTAssertNotEqual(
        RemoteServerExplanation(code: code, context: context).message,
        RemoteServerExplanation(code: code).message, code)
    }
  }

  func testTheSecondLineNamesTheRouteInUseOrWhetherItRetries() throws {
    for (server, isUnavailable, line) in [
      (Server(route: "lan"), false, "Connected · Local network"),
      (Server(route: "vpn"), false, "Connected · VPN"),
      (Server(route: "ssh"), false, "Connected · SSH"),
      (Server(), false, "Connected"),
      (Server(route: "lan"), true, "Unavailable"),
      (Server(status: "connecting"), false, "Connecting"),
      (Server(status: "offline", reason: "network_unreachable"), false, "Offline · Retrying"),
      (Server(status: "offline", reason: "not_paired"), false, "Offline · Not paired"),
      (
        Server(status: "offline", reason: "not_paired", profileID: ServersStub.profileID), false,
        "Offline · Retrying"
      ),
      (Server(status: "off"), false, "Off"),
    ] {
      let row = try JSONDecoder().decode(
        RemoteServerRow.self, from: JSONSerialization.data(withJSONObject: server.json))
      XCTAssertEqual(row.statusLine(isUnavailable: isUnavailable), line)
    }
  }

  func testTheArrowOpensTheRoutesAndVoiceOverReadsEachInOneStop() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = ServersStub.World()
    world.servers = [Server(route: "lan", profileID: ServersStub.profileID, routes: Server.both)]
    let page = try await serversPage(ServersStub(world))
    try await waitFor { element(page, "servers.row.routes") != nil }
    XCTAssertNil(element(page, "servers.route"))

    press(element(page, "servers.row.routes"))
    try await waitFor { element(page, "servers.route") != nil }
    XCTAssertEqual(
      routes(page),
      [
        "Local network, 10.0.10.10, In use", "VPN, 100.67.201.66, Not reachable",
        "SSH, Profile mini, Ready",
      ])
    XCTAssertNil(element(page, "servers.route.add"))
    XCTAssertTrue(texts(page).contains("Actions for the SSH route to mini"))

    press(element(page, "servers.row.routes"))
    try await waitFor { element(page, "servers.route") == nil }
  }

  func testAddSSHRouteAndTheRouteMenuDependOnWhatTheServerHas() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let sshOnly = Server.Route(kind: "ssh", status: "ready")
    let lanOnly = Server.Route(kind: "lan", status: "ready", address: "10.0.10.10")
    for (server, shown, offersAdd) in [
      (Server(routes: [lanOnly]), ["Local network, 10.0.10.10, Ready"], true),
      (
        Server(profileID: ServersStub.profileID, routes: [sshOnly]), ["SSH, Profile mini, Ready"],
        false
      ),
      // Off: no status, and the profile may not have been loaded.
      (
        Server(
          status: "off", profileID: ServersStub.profileID, profileLabel: nil,
          routes: [.init(kind: "ssh")]), ["SSH"], false
      ),
    ] {
      var world = ServersStub.World()
      world.servers = [server]
      let page = try await serversPage(ServersStub(world))
      try await waitFor { element(page, "servers.row.routes") != nil }
      press(element(page, "servers.row.routes"))
      try await waitFor { element(page, "servers.route") != nil }
      XCTAssertEqual(routes(page), shown)
      XCTAssertEqual(element(page, "servers.route.add") != nil, offersAdd, "\(shown)")
      XCTAssertFalse(texts(page).contains("Actions for the SSH route to mini"), "\(shown)")
      if offersAdd {
        page.window.orderFront(nil)
        press(element(page, "servers.route.add"))
        try await waitFor {
          page.window.attachedSheet?.contentView.map {
            texts(in: $0).contains("Add SSH Route to mini")
          } == true
        }
      }
      page.window.close()
    }

    var world = ServersStub.World()
    world.servers = [Server()]
    let page = try await serversPage(ServersStub(world))
    try await waitFor { texts(page).contains("mini") }
    XCTAssertNil(element(page, "servers.row.routes"))
  }

  func testAddingAnSSHRouteSendsTheProfileAndADifferentMacKeepsTheSheetOpen() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    var world = ServersStub.World()
    world.servers = [Server(route: "lan", routes: [])]
    world.failures = ["servers.setProfile": .init(code: "identity_mismatch", phase: "checkVersion")]
    let stub = ServersStub(world)
    let presented = try await present(stub) { runtime in
      RemoteServerSSHRouteSheet(
        runtime: runtime, row: runtime.snapshot!.servers[0], chosenProfile: ServersStub.profileID)
    }
    try await waitFor { isEnabled(presented.sheet, "servers.sheet.submit") == true }
    press(element(in: presented.sheet, "servers.sheet.submit"))
    try await waitFor {
      texts(in: presented.sheet).contains("This profile leads to a different Mac.")
    }
    XCTAssertNotNil(presented.page.window.attachedSheet)

    await stub.change { $0.failures = [:] }
    press(element(in: presented.sheet, "servers.sheet.submit"))
    try await waitFor { presented.page.window.attachedSheet == nil }
    let sent = Call(
      "servers.setProfile",
      ["id": world.servers[0].id.uuidString, "profileID": ServersStub.profileID.uuidString])
    let calls = await stub.calls
    XCTAssertEqual(calls, [sent, sent])
  }

  func testChangingTheProfileStartsWithTheCurrentOneAndRemovingTheRouteSendsItsServer()
    async throws
  {
    let restore = enableAccessibility()
    defer { restore() }
    var world = ServersStub.World()
    world.servers = [Server(profileID: ServersStub.profileID, routes: Server.both)]
    let stub = ServersStub(world)
    let presented = try await present(stub) { runtime in
      RemoteServerSSHRouteSheet(runtime: runtime, row: runtime.snapshot!.servers[0])
    }
    try await waitFor { element(in: presented.sheet, "servers.route.profile") != nil }
    XCTAssertEqual(text(element(in: presented.sheet, "servers.route.profile")), "mini")
    // Nothing to save until another profile is chosen.
    XCTAssertEqual(isEnabled(presented.sheet, "servers.sheet.submit"), false)

    try await presented.runtime.removeProfile(for: world.servers[0].id)
    let calls = await stub.calls
    XCTAssertEqual(
      calls, [Call("servers.removeProfile", ["id": world.servers[0].id.uuidString])])
  }

  func testDetailsOffersRetryOnlyWhenThereIsSomethingToRetry() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    // Retry drops a working link, and Return presses the button.
    for (server, enabled) in [
      (Server(route: "lan"), false), (Server(status: "offline", reason: "not_paired"), true),
    ] {
      var world = ServersStub.World()
      world.servers = [server]
      let presented = try await present(ServersStub(world)) { runtime in
        RemoteServerDetailsSheet(runtime: runtime, initialRow: runtime.snapshot!.servers[0])
      }
      XCTAssertEqual(button("Retry", in: presented.sheet)?.isAccessibilityEnabled?(), enabled)
      presented.page.window.close()
    }
  }

  func testFitsTheSmallestWidthAtALargeInterfaceFont() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try await assertAsync(
      true, await owner.save(.uiFontSize, value: "20", expected: try owner.source()))
    var world = ServersStub.World()
    world.servers = [
      Server(
        name: "A Mac with a very long name indeed", route: "lan",
        profileID: ServersStub.profileID,
        profileLabel: "A profile with a very long name indeed", routes: Server.both)
    ]
    let page = try await serversPage(ServersStub(world), width: IbudoTheme.scaled(470))
    try await waitFor { element(page, "servers.row.routes") != nil }
    press(element(page, "servers.row.routes"))
    try await waitFor { element(page, "servers.route") != nil }
    let sheet = host(
      AddRemoteServerSheet(runtime: try await runtime(ServersStub(world))), width: 440)
    try await waitFor { element(sheet, "servers.sheet.submit") != nil }
    sheet.window.setContentSize(sheet.view.fittingSize)
    sheet.window.layoutIfNeeded()

    for (hosted, identifiers) in [
      (page, ["servers.row.routes", "servers.route"]),
      (sheet, ["servers.add.address", "servers.add.code", "servers.sheet.submit"]),
    ] {
      let content = hosted.window.convertToScreen(try XCTUnwrap(hosted.window.contentView).frame)
      for identifier in identifiers {
        let found = accessibilityTree(hosted.view).filter {
          $0.accessibilityIdentifier?() == identifier
        }
        XCTAssertFalse(found.isEmpty, identifier)
        for element in found {
          let frame = try XCTUnwrap(element.accessibilityFrame?(), identifier)
          XCTAssertGreaterThanOrEqual(frame.minX, content.minX, identifier)
          XCTAssertLessThanOrEqual(frame.maxX, content.maxX, identifier)
        }
      }
    }
  }

  private func runtime(_ stub: ServersStub) async throws -> RemoteServersRuntime {
    let runtime = RemoteServersRuntime(
      client: .init(transport: stub), pasteboard: .withUniqueName())
    let observer = Task { await runtime.observe() }
    addTeardownBlock { observer.cancel() }
    try await waitFor { runtime.snapshot != nil }
    return runtime
  }

  private func serversPage(_ stub: ServersStub, width: CGFloat = 700) async throws -> Page {
    let runtime = try await runtime(stub)
    return host(
      SettingsForm { ServersSettingsView(runtime: runtime, showsAddServer: .constant(false)) },
      width: width)
  }

  private struct Presented {
    let runtime: RemoteServersRuntime
    let page: Page
    let sheet: NSView
  }

  /// Shows a sheet as the app does, so it can close itself.
  private func present<Sheet: View>(
    _ stub: ServersStub, _ content: @escaping @MainActor (RemoteServersRuntime) -> Sheet
  ) async throws -> Presented {
    let runtime = try await runtime(stub)
    let page = host(Presenter { content(runtime) }, width: 600)
    page.window.orderFront(nil)
    try await waitFor {
      page.window.attachedSheet?.contentView.map {
        button("Cancel", in: $0) != nil || button("Close", in: $0) != nil
      } == true
    }
    let sheet = try XCTUnwrap(page.window.attachedSheet?.contentView)
    return Presented(runtime: runtime, page: page, sheet: sheet)
  }

  private struct Presenter<Sheet: View>: View {
    @ViewBuilder let content: () -> Sheet
    @State private var isShown = true

    var body: some View {
      Color.clear.sheet(isPresented: $isShown, content: content)
    }
  }

  /// The editable text fields, top to bottom.
  private func fields(_ view: NSView) -> [NSTextField] {
    func collect(_ view: NSView) -> [NSTextField] {
      if let field = view as? NSTextField, field.isEditable { return [field] }
      return view.subviews.flatMap(collect)
    }
    return collect(view).sorted {
      $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY
    }
  }

  /// Replaces a field's text as a paste does.
  private func type(_ text: String, into index: Int, of view: NSView) throws {
    let all = fields(view)
    let field = try XCTUnwrap(all.indices.contains(index) ? all[index] : nil)
    XCTAssertEqual(view.window?.makeFirstResponder(field), true)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
  }

  private func button(_ title: String, in view: NSView) -> AnyObject? {
    accessibilityTree(view).first {
      $0.accessibilityRole?() == .button
        && ($0.accessibilityLabel?() == title || ($0 as? NSButton)?.title == title)
    }
  }

  private func isEnabled(_ view: NSView, _ identifier: String) -> Bool? {
    element(in: view, identifier)?.isAccessibilityEnabled?()
  }

  /// "Complete" or "Failed" for a step of an attempt.
  private func step(_ title: String, in view: NSView) -> String? {
    accessibilityTree(view).first {
      $0.accessibilityLabel?() == title && text($0) != nil
    }.flatMap { text($0) }
  }

  private func routes(_ page: Page) -> [String] {
    var seen: [String] = []
    for found in accessibilityTree(page.view)
    where found.accessibilityIdentifier?() == "servers.route" {
      if let label = found.accessibilityLabel?() { seen.append(label) }
    }
    return seen
  }
}

/// The `servers.*` and profile methods of this Mac's server.
private actor ServersStub: ServerServiceTransport {
  static let profileID = UUID()

  struct Server: Sendable {
    struct Route: Sendable {
      var kind: String
      var status: String?
      var address: String?
    }

    static let both = [
      Route(kind: "lan", status: "in_use", address: "10.0.10.10"),
      Route(kind: "vpn", status: "unreachable", address: "100.67.201.66"),
      Route(kind: "ssh", status: "ready"),
    ]

    var id = UUID()
    var name = "mini"
    var status = "connected"
    var reason: String?
    var route: String?
    var profileID: UUID?
    var profileLabel: String? = "mini"
    var routes: [Route] = []

    var json: [String: Any] {
      var row: [String: Any] = [
        "id": id.uuidString, "displayName": name, "installationID": "remote-\(id)",
        "status": status,
        "routes": routes.map { route in
          var listed = ["kind": route.kind]
          listed["status"] = route.status
          listed["address"] = route.address
          return listed
        },
      ]
      if status == "connected" {
        row["endpoint"] = ["socketPath": "/fixture/remote.sock", "epoch": "remote"]
      }
      if let profileID {
        row["profileID"] = profileID.uuidString
        row["profileLabel"] = profileLabel
      }
      row["reason"] = reason.map { ["code": $0] }
      row["route"] = route
      return row
    }
  }

  struct Failure: Sendable {
    var code: String
    var phase: String
  }

  struct Call: Sendable, Equatable {
    let method: String
    let payload: [String: String]

    init(_ method: String, _ payload: [String: String]) {
      self.method = method
      self.payload = payload
    }
  }

  struct World: Sendable {
    var servers: [Server] = []
    /// Failures by method.
    var failures: [String: Failure] = [:]
  }

  private var world: World
  private var revision = 1
  private(set) var calls: [Call] = []

  init(_ world: World) { self.world = world }

  func change(_ edit: @Sendable (inout World) -> Void) {
    edit(&world)
    revision += 1
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(outer["service"] as? [String: Any])
    let method = try XCTUnwrap(service["method"] as? String)
    var reply: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(service["id"]),
      "identity": ["serverID": "local", "epoch": "process"],
    ]
    switch method {
    case "server.info":
      reply["result"] = [
        "hostname": "book", "home": "/home", "os": "darwin", "methods": ["servers.list"],
      ]
    case "servers.list":
      reply["result"] = [
        "local": ["hostname": "book", "protocolVersion": 3],
        "servers": world.servers.map(\.json),
      ]
    case "changes.wait":
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let after = try XCTUnwrap(payload["after"] as? NSNumber).intValue
      while revision <= after { try await Task.sleep(for: .milliseconds(2)) }
      reply["result"] = [String: String]()
    case "ssh.profiles.list":
      let profile = try SSHProfile(
        id: Self.profileID, profileRevision: 1, displayName: "mini", address: "mini.invalid",
        createdAt: Date(), updatedAt: Date())
      reply["result"] = [
        "profiles": [
          try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(SSHProfileReadResult.valid(profile)))
        ]
      ]
    case "servers.add", "servers.setProfile", "servers.removeProfile":
      let payload = try XCTUnwrap(service["payload"] as? [String: String])
      calls.append(Call(method, payload))
      if let failure = world.failures[method] {
        reply["error"] = ["code": failure.code, "message": failure.code, "phase": failure.phase]
      } else if method == "servers.add" {
        reply["result"] = Server().json
      } else {
        reply["result"] = [String: String]()
      }
    default:
      XCTFail("Unexpected method \(method)")
    }
    reply["revision"] = revision
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
