import Foundation
import IbudoCore
import XCTest

final class RemoteServerContractsSwiftPMTests: XCTestCase {
  func testServerInfoDecodesDeviceKindAndAcceptsOlderServers() throws {
    let old = #""hostname":"mini","home":"/home","os":"darwin","methods":[]"#
    let decoder = JSONDecoder()
    let legacy = try decoder.decode(ServerInfo.self, from: Data("{\(old)}".utf8))
    XCTAssertNil(legacy.deviceKind)
    let current = try decoder.decode(
      ServerInfo.self, from: Data(#"{\#(old),"deviceKind":"mini"}"#.utf8))
    XCTAssertEqual(current.deviceKind, "mini")
  }

  func testSnapshotDecodesDeviceKindsAndLocalColorPreferencesWhenPresent() throws {
    let local = #""hostname":"book","protocolVersion":1"#
    let row = #"""
      "id":"1E21EFD0-BB80-49F4-998A-C24B4CCE2179","profileID":"D644173E-436D-4202-AC5B-12314CBD29E4",
      "displayName":"Mini","installationID":"installation","status":"offline"
      """#
    let decoder = JSONDecoder()
    let legacy = try decoder.decode(
      RemoteServersSnapshot.self, from: Data(#"{"local":{\#(local)},"servers":[{\#(row)}]}"#.utf8))
    XCTAssertNil(legacy.local.deviceKind)
    XCTAssertNil(legacy.servers.first?.deviceKind)
    XCTAssertNil(legacy.servers.first?.color)
    XCTAssertNil(legacy.colorPalette)

    let current = try decoder.decode(
      RemoteServersSnapshot.self,
      from: Data(
        #"""
        {"local":{\#(local),"deviceKind":"laptop"},"colorPalette":["#3B82F6"],
        "servers":[{\#(row),"deviceKind":"mini","color":"#3B82F6"}]}
        """#.utf8))
    XCTAssertEqual(current.local.deviceKind, "laptop")
    XCTAssertEqual(current.servers.first?.deviceKind, "mini")
    XCTAssertEqual(current.servers.first?.color, "#3B82F6")
    XCTAssertEqual(current.colorPalette, ["#3B82F6"])
    XCTAssertEqual(ServerDeviceKind(reported: legacy.local.deviceKind).symbolName, "server.rack")
    XCTAssertEqual(ServerDeviceKind(reported: "future-device").symbolName, "server.rack")
  }

  func testListMetadataDecodesOptionalVersions() throws {
    let row = #"""
      "id":"1E21EFD0-BB80-49F4-998A-C24B4CCE2179","profileID":"D644173E-436D-4202-AC5B-12314CBD29E4",
      "displayName":"Mini","installationID":"installation","status":"offline"
      """#
    func snapshot(_ local: String, _ extra: String) throws -> RemoteServersSnapshot {
      try JSONDecoder().decode(
        RemoteServersSnapshot.self,
        from: Data(#"{"local":{\#(local)},"servers":[{\#(row)\#(extra)}]}"#.utf8))
    }
    let old = try snapshot(#""hostname":"book","protocolVersion":3"#, "")
    XCTAssertNil(old.local.minimumProtocolVersion)
    XCTAssertNil(old.servers.first?.minimumProtocolVersion)
    XCTAssertNil(old.local.serverVersion)
    XCTAssertNil(old.servers.first?.serverVersion)
    let new = try snapshot(
      #""hostname":"book","protocolVersion":4,"minimumProtocolVersion":3,"serverVersion":"0.2.0""#,
      #","protocolVersion":4,"minimumProtocolVersion":3,"serverVersion":"0.1.0""#)
    XCTAssertEqual(new.local.minimumProtocolVersion, 3)
    XCTAssertEqual(new.servers.first?.minimumProtocolVersion, 3)
    XCTAssertEqual(new.local.serverVersion, "0.2.0")
    XCTAssertEqual(new.servers.first?.serverVersion, "0.1.0")
  }

  func testRowDecodesWithoutAProfileAndWithAnUnknownRoute() throws {
    let base = #"""
      "id":"1E21EFD0-BB80-49F4-998A-C24B4CCE2179","displayName":"Mini",
      "installationID":"installation","status":"connected"
      """#
    func row(_ extra: String) throws -> RemoteServerRow {
      try JSONDecoder().decode(RemoteServerRow.self, from: Data("{\(base)\(extra)}".utf8))
    }
    let today = try row(#","profileID":"D644173E-436D-4202-AC5B-12314CBD29E4","route":"ssh""#)
    XCTAssertEqual(today.profileID?.uuidString, "D644173E-436D-4202-AC5B-12314CBD29E4")
    XCTAssertEqual(today.route, .ssh)
    let network = try row(#","route":"lan""#)
    XCTAssertNil(network.profileID)
    XCTAssertEqual(network.route, .lan)
    XCTAssertNil(try row(#","route":"carrier-pigeon""#).route)
    XCTAssertNil(try row("").route)
  }

  func testRoutesKeepTheirOrderAndAnUnknownOneDropsAlone() throws {
    let base = #"""
      "id":"1E21EFD0-BB80-49F4-998A-C24B4CCE2179","displayName":"Mini",
      "installationID":"installation","status":"connected"
      """#
    func routes(_ extra: String) throws -> [RemoteServerRouteState] {
      try JSONDecoder().decode(RemoteServerRow.self, from: Data("{\(base)\(extra)}".utf8)).routes
    }
    let listed = try routes(
      #"""
      ,"routes":[{"kind":"vpn","address":"100.67.201.66","status":"in_use"},
      {"kind":"relay","status":"ready"},{"kind":"lan","address":"10.0.10.10","status":"degraded"},
      {"kind":"lan","address":"10.0.10.11","status":"unreachable"},
      {"kind":"lan","address":"10.0.10.12"},{"kind":"lan"}]
      """#)
    XCTAssertEqual(listed.map(\.kind), [.vpn, .lan, .lan])
    XCTAssertEqual(listed.map(\.status), [.inUse, .unreachable, nil])
    XCTAssertEqual(listed.map(\.address), ["100.67.201.66", "10.0.10.11", "10.0.10.12"])
    XCTAssertEqual(try routes(""), [])
  }

  func testTerminalRangeRulesMatchTheServer() {
    XCTAssertEqual(ServerProtocol.terminalRange, 3...3)
    XCTAssertEqual(ServerProtocol.peerTerminalRange(minimum: nil, current: 3), 3...3)
    XCTAssertEqual(ServerProtocol.peerTerminalRange(minimum: 1, current: 4), 1...4)
    XCTAssertEqual(ServerProtocol.peerTerminalRange(minimum: 0, current: 3), 3...3)
    XCTAssertNil(ServerProtocol.peerTerminalRange(minimum: -1, current: 3))
    XCTAssertNil(ServerProtocol.peerTerminalRange(minimum: 4, current: 3))
    XCTAssertNil(ServerWireVersionMismatch(viewer: 3...5, remote: 5...9))
    XCTAssertNil(ServerWireVersionMismatch(viewer: 3...5, remote: 1...3))
    XCTAssertEqual(ServerWireVersionMismatch(viewer: 3...5, remote: 6...7), .viewerLower)
    XCTAssertEqual(ServerWireVersionMismatch(viewer: 3...5, remote: 1...2), .remoteLower)
    // The envelope version is an exact match.
    XCTAssertEqual(ServerProtocol.envelopeVersion, 1)
    XCTAssertEqual(ServerWireVersionMismatch(viewer: 1, remote: 2), .viewerLower)
    XCTAssertEqual(ServerWireVersionMismatch(viewer: 1, remote: 0), .remoteLower)
  }

  func testTextColorUsesRelativeLuminance() throws {
    for hex in ["#000000", "#0000FF", "#757575"] {
      XCTAssertFalse(try XCTUnwrap(RemoteServerColor(hex: hex)).usesDarkText)
    }
    for hex in ["#FFFFFF", "#00FF00", "#767676"] {
      XCTAssertTrue(try XCTUnwrap(RemoteServerColor(hex: hex)).usesDarkText)
    }
  }
}
