import Foundation
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoServices

final class SessionServerRowsTests: XCTestCase {
  private let identity = ServerIdentity(serverID: "owner", epoch: "epoch")

  private func batch(_ json: String) throws -> ServerSessionEvent.Batch {
    let frame = try ServerSessionStream.decode(Data(json.utf8), identity: identity)
    guard case .event(.batch(let batch)) = frame else {
      XCTFail("expected a session.batch frame")
      throw CancellationError()
    }
    return batch
  }

  func testEveryTableMapsToItsStorageRowsAndDeleteKeys() throws {
    let stamp = "2026-01-02T03:04:05Z"
    let wire = try batch(
      """
      {"type":"session.batch","sequence":7,"sessionRevision":"r7","upserts":{
        "windows":[{"id":"w","selectedWorkspaceID":"base","payload":"win","updatedAt":"\(stamp)"}],
        "workspaces":[{"id":"base","windowID":"w","position":0,"payload":"ws","updatedAt":"\(stamp)"}],
        "workspaceTabs":[{"id":"t","windowID":"w","workspaceID":"base","position":1,"payload":"tab","updatedAt":"\(stamp)"}],
        "paneTabs":[{"id":"p","workspaceTabID":"t","position":1,"kind":"terminal","payload":"pane","updatedAt":"\(stamp)"}],
        "layoutSnapshots":[{"workspaceTabID":"t","layoutVersion":2,"payload":"layout","updatedAt":"\(stamp)"}]},
       "deletes":[{"table":"windows","id":"w0"},{"table":"workspaces","id":"ws0"},
        {"table":"workspaceTabs","id":"t0"},{"table":"paneTabs","id":"p0"},{"table":"layouts","id":"t0"}]}
      """)

    let rows = SessionRowBatch(wire)

    XCTAssertEqual(rows.sequence, 7)
    XCTAssertEqual(rows.sessionRevision, "r7")
    XCTAssertEqual(rows.windows.map(\.id), ["w"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["t"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["p"])
    XCTAssertEqual(rows.layoutSnapshots.map(\.workspaceTabID), ["t"])
    XCTAssertEqual(rows.layoutSnapshots.first?.layoutVersion, 2)
    XCTAssertEqual(rows.paneTabs.first?.updatedAt, ISO8601Timestamp.date(from: stamp))
    XCTAssertEqual(
      rows.deletes,
      [
        SessionRowKey(table: .windows, id: "w0"), SessionRowKey(table: .workspaces, id: "ws0"),
        SessionRowKey(table: .workspaceTabs, id: "t0"), SessionRowKey(table: .paneTabs, id: "p0"),
        SessionRowKey(table: .layoutSnapshots, id: "t0"),
      ])
  }

  func testAbsentTablesAreEmpty() throws {
    let wire = try batch(
      """
      {"type":"session.batch","sequence":8,"sessionRevision":"r8","upserts":{
        "paneTabs":[{"id":"p","workspaceTabID":"t","position":1,"kind":"terminal","payload":"pane","updatedAt":"2026-01-02T03:04:05Z"}]}}
      """)

    let rows = SessionRowBatch(wire)

    XCTAssertEqual(rows.paneTabs.map(\.id), ["p"])
    XCTAssertTrue(rows.windows.isEmpty)
    XCTAssertTrue(rows.workspaces.isEmpty)
    XCTAssertTrue(rows.workspaceTabs.isEmpty)
    XCTAssertTrue(rows.layoutSnapshots.isEmpty)
    XCTAssertTrue(rows.deletes.isEmpty)
  }
}
