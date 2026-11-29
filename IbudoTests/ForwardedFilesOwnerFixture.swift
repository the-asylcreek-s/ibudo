import Foundation
import IbudoCore
import IbudoServices
import XCTest

actor FilesOwnerFixture: ServerServiceTransport {
  let identity: ServerIdentity
  let session: SessionPersistenceTransport
  private var files: [String: String]
  private var paused: Set<String>
  private var pending: [CheckedContinuation<Void, Never>] = []
  private(set) var requests: [String] = []
  var fileRequests: [String] { requests.filter { $0.hasPrefix("files.") } }
  var snippetRequests: [String] { requests.filter { $0.hasPrefix("snippets.") } }
  private var watchRevision: UInt64 = 0
  private var searchPage: [[String: Any]] = []
  private var watchCancelled = false
  private var failFirstSearch: Bool
  private var toolSnapshots: [String: RemoteToolSnapshotEvent] = [:]
  private var pendingToolOpen: [String: String]?
  private var toolOpenDeadline: Int64?
  private(set) var toolOpenReply: [String: String]?

  func publishToolOpen(
    tabID: String, paneID: String, path: String, root: String, deadline: Date = Date().addingTimeInterval(4)
  ) {
    toolOpenDeadline = Int64(deadline.timeIntervalSince1970 * 1_000)
    pendingToolOpen = [
      "id": "request", "workspaceTabID": tabID, "paneContentID": paneID,
      "path": path, "rootPath": root,
    ]
  }

  private var toolReplyEpoch: String?
  private(set) var toolActions: [RemoteToolActionRequest] = []
  var toolRequests: [String] { requests.filter { $0.hasPrefix("tools.") } }

  func publishTools(_ snapshot: RemoteToolSnapshotEvent) {
    toolSnapshots[snapshot.address.paneContentID] = snapshot
  }

  func replaceToolReplyEpoch(_ epoch: String) { toolReplyEpoch = epoch }

  init(
    replies: [SessionPersistenceTransport.Reply],
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    files: [String: String] = [:], paused: Set<String> = [], failFirstSearch: Bool = false,
    snippetTitle: String? = nil
  ) {
    self.identity = identity
    self.session = SessionPersistenceTransport(
      replies: replies, identity: identity, snippetTitle: snippetTitle)
    self.files = files
    self.paused = paused
    self.failFirstSearch = failFirstSearch
  }

  func notifyFileChange() { watchRevision += 1 }

  func addFile(_ path: String) { files[path] = "owner" }

  func waitForRequests(_ methods: Set<String>) async throws -> Bool {
    for _ in 0..<200 {
      if methods.isSubset(of: fileRequests) { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func waitForWatchCancellation() async throws -> Bool {
    for _ in 0..<200 {
      if watchCancelled { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func resumeRequests() {
    paused.removeAll()
    let requests = pending
    pending.removeAll()
    for request in requests { request.resume() }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    requests.append(method)
    if method.hasPrefix("tools.open.") {
      return try await exchangeToolOpen(method, call: call)
    }
    if method.hasPrefix("tools.") {
      return try exchangeTool(method, call: call)
    }
    guard method.hasPrefix("files.") else {
      return try await session.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let root = try XCTUnwrap(payload["root"] as? String)
    let result: Any
    switch method {
    case "files.list":
      let path = try XCTUnwrap(payload["path"] as? String)
      let entries: [[String: Any]] = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard (file as NSString).deletingLastPathComponent == path else { return nil }
        return [
          "name": (file as NSString).lastPathComponent, "kind": "file", "size": body.utf8.count,
        ]
      }
      result = ["entries": entries, "limited": false, "token": "", "pages": 0]
    case "files.search":
      if failFirstSearch {
        failFirstSearch = false
        throw ServerServiceError.disconnected
      }
      // Like the server, a scan keeps what it found; later changes need another scan.
      searchPage = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard file.hasPrefix(root + "/") else { return nil }
        return ["path": file, "kind": "file", "size": body.utf8.count]
      }
      result = [
        "token": "search", "pages": 1,
        "summary": [
          "skipped": 0, "limited": 0, "depth": 1, "elapsed": 1, "reasons": [],
        ],
      ]
    case "files.page":
      result = searchPage
    case "files.watch":
      do {
        guard watchRevision > 0 else {
          try await Task.sleep(for: .seconds(30))
          throw ServerServiceError.disconnected
        }
        let after = try XCTUnwrap(payload["after"] as? UInt64)
        while after == watchRevision { try await Task.sleep(for: .milliseconds(10)) }
        result = ["after": watchRevision, "changed": after != 0]
      } catch {
        watchCancelled = Task.isCancelled
        throw error
      }
    case "files.stat", "files.read":
      let path = try XCTUnwrap(payload["path"] as? String)
      let data = Data(try XCTUnwrap(files[path]).utf8)
      if method == "files.read" {
        result = [
          "kind": "file", "size": data.count, "offset": 0, "data": data.base64EncodedString(),
          "revision": "fixture", "hasMore": false,
        ]
      } else {
        result = ["kind": "file", "size": data.count]
      }
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "result": result, "identity": owner,
      ],
    ])
  }

  private func exchangeToolOpen(_ method: String, call: [String: Any]) async throws -> Data {
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    XCTAssertEqual(
      call["identity"] as? [String: String],
      ["serverID": identity.serverID, "epoch": identity.epoch])
    let result: [String: Any]
    if method == "tools.open.claim" {
      if let request = pendingToolOpen, let deadline = toolOpenDeadline {
        XCTAssertEqual(
          payload["workspaceTabIDs"] as? [String], request["workspaceTabID"].map { [$0] })
        pendingToolOpen = nil
        result = ["request": request, "claimToken": "claim", "expiresAtUnixMs": deadline]
      } else {
        try await Task.sleep(for: .seconds(20))
        result = [:]
      }
    } else {
      toolOpenReply = try XCTUnwrap(payload as? [String: String])
      result = [:]
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "result": result,
        "identity": ["serverID": identity.serverID, "epoch": identity.epoch],
      ],
    ])
  }

  private func exchangeTool(_ method: String, call: [String: Any]) throws -> Data {
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let terminal = try XCTUnwrap(payload["terminalID"] as? String)
    let result: [String: Any]
    switch method {
    case "tools.read":
      if let snapshot = toolSnapshots[terminal] {
        result = [
          "terminalID": terminal, "state": "available",
          "incarnation": snapshot.address.remoteCapabilitySessionID,
          "expiresAtUnixMs": Int64(Date().addingTimeInterval(15).timeIntervalSince1970 * 1000),
          "snapshot": try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)),
        ]
      } else {
        result = ["terminalID": terminal, "state": "unavailable"]
      }
    case "tools.action":
      let action = try XCTUnwrap(payload["action"])
      let decoded = try JSONDecoder().decode(
        RemoteToolActionRequest.self, from: JSONSerialization.data(withJSONObject: action))
      XCTAssertEqual(terminal, decoded.address.paneContentID)
      XCTAssertEqual(payload["incarnation"] as? String, decoded.address.remoteCapabilitySessionID)
      toolActions.append(decoded)
      result = [:]
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "result": result,
        "identity": ["serverID": identity.serverID, "epoch": toolReplyEpoch ?? identity.epoch],
      ],
    ])
  }

}
