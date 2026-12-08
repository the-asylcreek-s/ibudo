import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

// These are the same JSON fixtures as TerminalServer/internal/server/host_composer_test.go.
private let ownerFixture =
  #"{"id":"note-1","location":{"kind":"ownerFile","path":"/repo/a.txt","rootPath":"/repo"},"lineRange":{"startLine":2,"endLine":3},"selectedText":"one\ntwo","selectedTextWasTruncated":true,"commentText":"Explain this.","diffSide":"new","diffProvenance":{"sourceKey":"changes","anchor":{"start":{"fileID":"a","lineID":"2","side":"new","offset":0},"end":{"fileID":"a","lineID":"3","side":"new","offset":3}},"selectedTextDigest":"digest","lane":"unstaged","contextLines":3}}"#
private let sshFixture =
  #"{"id":"ssh-note","location":{"kind":"ssh","path":"/repo/a.txt","rootPath":"/repo","sourcePaneContentID":"pane","launchIdentity":{"kind":"profile","profileID":"9AE01BE0-9527-4A9C-A1B1-EA9895319DE3","profileRevision":1,"snapshot":{"address":"owner.example","authenticationMode":"agent_or_default","identityFileReferences":[],"supportedOptions":{"setEnv":[]}}},"sourceName":"Owner","sourceTarget":{"locality":"remote","paneContentID":"pane","cwdSource":"ssh_remote","path":"/repo","remoteConnectionGeneration":"76EDC291-CBFE-4FBA-AD84-0DAA7B24F726","remoteCapabilitySessionID":"cap","remoteSession":{"remoteCapabilitySessionID":"cap","paneContentID":"pane","connectionGeneration":"generation"},"remoteTool":{"remoteCapabilitySessionID":"cap","paneContentID":"pane","connectionGeneration":"generation","toolKind":"nvim","toolInstanceID":"tool","toolGeneration":9007199254740993},"registrationGeneration":5}},"lineRange":{"startLine":1,"endLine":1},"selectedText":"a","selectedTextWasTruncated":false,"commentText":"Explain this."}"#

final class ServerComposerServiceTests: XCTestCase {
  private let identity = ServerIdentity(serverID: "owner", epoch: "process")

  func testSharedWireFixturesAndMapping() throws {
    for fixture in [ownerFixture, sshFixture] {
      let data = Data(fixture.utf8)
      let wire = try JSONDecoder().decode(ServerComposerComment.self, from: data)
      let comment = try wire.sourceComment()
      let mapped = try ServerComposerComment(comment)
      XCTAssertEqual(wire, mapped)
      let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
      let reencoded = try JSONEncoder().encode(mapped)
      XCTAssertEqual(try JSONSerialization.jsonObject(with: reencoded) as? NSDictionary, original)
    }

    let local = try JSONDecoder().decode(ServerComposerComment.self, from: Data(ownerFixture.utf8))
    XCTAssertEqual(try local.sourceComment().location.ownerFile?.path, "/repo/a.txt")
    XCTAssertTrue(try local.sourceComment().selectedTextWasTruncated)
    XCTAssertEqual(try local.sourceComment().diffProvenance?.lane, .unstaged)

    let ssh = try JSONDecoder().decode(ServerComposerComment.self, from: Data(sshFixture.utf8))
    let remote = try ssh.sourceComment()
    XCTAssertEqual(remote.location.remote?.sourceName, "Owner")
    XCTAssertEqual(remote.remoteTarget?.remoteTool?.toolGeneration, 9_007_199_254_740_993)
    XCTAssertEqual(remote.remoteTarget?.registrationGeneration, 5)
  }

  func testSharedLocationValidationFixtures() throws {
    let fixturesURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("TerminalServer/testdata/composer-location-wire.json")
    let fixtures = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: fixturesURL)) as? [[String: Any]])
    for fixture in fixtures {
      let name = try XCTUnwrap(fixture["name"] as? String)
      let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(fixture["comment"]))
      if let expectedPath = fixture["decodedPath"] as? String {
        let wire = try JSONDecoder().decode(ServerComposerComment.self, from: data)
        XCTAssertEqual(try wire.sourceComment().location.path, expectedPath, name)
      } else {
        XCTAssertThrowsError(try JSONDecoder().decode(ServerComposerComment.self, from: data), name)
      }
    }
  }

  func testOwnerDiffContextSurvivesWireMapping() throws {
    let base = try JSONDecoder().decode(ServerComposerComment.self, from: Data(ownerFixture.utf8))
    let provenance = try XCTUnwrap(base.diffProvenance)
    let context = DiffPaneContext(
      repoRoot: "/repo", sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "pane", selectedFile: "a.txt")
    let comment = try ComposerSourceComment(
      id: .init(base.id), location: .ownerFile(try XCTUnwrap(base.sourceComment().location.ownerFile)),
      lineRange: base.lineRange, selectedText: base.selectedText, commentText: base.commentText,
      diffSide: .new,
      diffProvenance: .init(
        sourceKey: provenance.sourceKey, anchor: provenance.anchor,
        selectedTextDigest: provenance.selectedTextDigest, lane: .staged,
        diffContext: context, contextLines: 25))
    let encoded = try JSONEncoder().encode(ServerComposerComment(comment))
    let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let wireProvenance = try XCTUnwrap(wire["diffProvenance"] as? [String: Any])
    // TerminalServer/internal/server/host_composer.go keeps the context only under this name.
    XCTAssertNotNil(wireProvenance["diffContext"])
    let decoded = try JSONDecoder().decode(ServerComposerComment.self, from: encoded)
    XCTAssertEqual(try decoded.sourceComment(), comment)
    XCTAssertEqual(decoded.diffProvenance?.diffContext, context)
    XCTAssertEqual(decoded.diffProvenance?.contextLines, 25)
  }

  func testServiceAndSinkUseTheOwnerAndComposerCursor() async throws {
    let transport = Host(identity: identity)
    let service = ServerComposerService(
      client: ServerServiceClient(transport: transport), identity: identity)
    let initial = try await service.list(tabID: "tab")
    XCTAssertEqual(initial.cursor, .init(identity: identity, revision: 4))
    XCTAssertEqual(initial.value.comments.map(\.id), ["note-1"])
    let next = try await service.waitForChanges(after: initial.cursor)
    XCTAssertEqual(next, .init(identity: identity, revision: 5))

    let comment = try ComposerSourceComment(
      id: .init("large"), location: LocalFileLocation(path: "/repo/a.txt"),
      lineRange: .init(startLine: 2, endLine: 3),
      selectedText: String(repeating: "x", count: 65_535) + "é", commentText: "Explain this.")
    XCTAssertEqual(comment.selectedText.utf8.count, 65_535)
    XCTAssertTrue(comment.selectedTextWasTruncated)
    let sink = SharedComposerComments(service: service)
    try await sink.add(comment, tabID: "tab")
    try await sink.update(id: comment.id, commentText: "Edited.", tabID: "tab")
    try await sink.remove(ids: [comment.id], tabID: "tab")

    let requests = await transport.methods
    XCTAssertEqual(
      requests,
      ["composer.list", "changes.wait", "composer.add", "composer.update", "composer.remove"])
    XCTAssertFalse(
      ServerComposerService.methods.contains("composer.update"),
      "An owner without composer.update must still sync comments")
  }

  func testStaleCursorIsRejectedBeforeSendingARequest() async throws {
    let transport = Host(identity: identity)
    let service = ServerComposerService(
      client: ServerServiceClient(transport: transport), identity: identity)
    let stale = ServerChangeCursor(
      identity: .init(serverID: identity.serverID, epoch: "previous"), revision: 4)
    do {
      _ = try await service.waitForChanges(after: stale)
      XCTFail("accepted old cursor")
    } catch {
      XCTAssertEqual(error as? ServerServiceError, .staleIdentity)
    }
    let requests = await transport.methods
    XCTAssertTrue(requests.isEmpty)
  }

  func testOnlyPinnedDirectOwnerCanRelistAfterEpochChange() async throws {
    let replacement = ServerIdentity(serverID: identity.serverID, epoch: "replacement")
    let transport = Host(identity: replacement)
    let client = ServerServiceClient(transport: transport)
    let oldInfo = try JSONDecoder().decode(ServerInfo.self, from: JSONSerialization.data(withJSONObject: [
      "hostname": "owner", "home": "/home", "os": "darwin", "methods": [],
      "directOwnerGUI": true, "serverOwnedStorage": true,
    ]))
    let pinned = try client.pinLocalOwner(.init(info: oldInfo, cursor: .init(identity: identity, revision: 0)))
    let original = ServerComposerService(client: pinned, identity: identity)

    let reconnect = try await original.reconnectLocalOwner()
    let refreshed = try XCTUnwrap(reconnect)
    XCTAssertEqual(refreshed.identity, replacement)
    XCTAssertEqual(pinned.pinnedLocalOwnerIdentity, replacement)
    let list = try await refreshed.list(tabID: "tab")
    XCTAssertEqual(list.cursor.identity, replacement)

    let other = ServerComposerService(client: client, identity: identity)
    let unexpected = try await other.reconnectLocalOwner()
    XCTAssertNil(unexpected)
    let requests = await transport.methods
    XCTAssertEqual(requests, ["server.info", "composer.list"])
  }

  private actor Host: ServerServiceTransport {
    let identity: ServerIdentity
    private(set) var methods: [String] = []

    init(identity: ServerIdentity) {
      self.identity = identity
    }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      let method = try XCTUnwrap(service["method"] as? String)
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let owner = ["serverID": identity.serverID, "epoch": identity.epoch]
      if method != "server.info" { XCTAssertEqual(service["identity"] as? [String: String], owner) }
      methods.append(method)

      var revision = 5
      let result: [String: Any]
      switch method {
      case "server.info":
        result = [
          "hostname": "owner", "home": "/home", "os": "darwin", "methods": [],
          "directOwnerGUI": true, "serverOwnedStorage": true,
        ]
      case "composer.list":
        XCTAssertEqual(payload["workspaceTabID"] as? String, "tab")
        revision = 4
        result = ["comments": [try JSONSerialization.jsonObject(with: Data(ownerFixture.utf8))]]
      case "changes.wait":
        XCTAssertEqual(payload["after"] as? Int, 4)
        XCTAssertEqual(payload["domains"] as? [String], ["composer"])
        result = [:]
      case "composer.add":
        XCTAssertEqual(payload["workspaceTabID"] as? String, "tab")
        XCTAssertGreaterThan(request.count, 64 * 1024)
        let comment = try XCTUnwrap(payload["comment"] as? [String: Any])
        XCTAssertEqual(comment["id"] as? String, "large")
        XCTAssertEqual(comment["selectedTextWasTruncated"] as? Bool, true)
        result = ["changed": true]
      case "composer.update":
        XCTAssertEqual(payload["workspaceTabID"] as? String, "tab")
        XCTAssertEqual(payload["commentID"] as? String, "large")
        XCTAssertEqual(payload["commentText"] as? String, "Edited.")
        result = ["changed": true]
      case "composer.remove":
        XCTAssertEqual(payload["workspaceTabID"] as? String, "tab")
        XCTAssertEqual(payload["commentIDs"] as? [String], ["large"])
        result = ["changed": true]
      default:
        XCTFail("unexpected method \(method)")
        result = [:]
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": try XCTUnwrap(service["id"]), "revision": revision,
          "identity": owner, "result": result,
        ],
      ])
    }
  }
}
