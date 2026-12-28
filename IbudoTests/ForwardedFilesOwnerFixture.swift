import Foundation
import IbudoCore
import IbudoServices
import XCTest

actor FilesOwnerFixture: ServerServiceTransport {
  let identity: ServerIdentity
  let session: SessionPersistenceTransport
  private let sshOwner: OwnerPaneService?
  private let sshGit: GitOwnerFixture?
  private var files: [String: String]
  private var directories: Set<String> = []
  private var paused: Set<String>
  private var copyReadPaths: Set<String> = []
  private var pending: [CheckedContinuation<Void, Never>] = []
  private(set) var composerAdds: [ServerComposerComment] = []
  private var composerComments: [String: [ServerComposerComment]] = [:]
  private var composerRevision: UInt64 = 1
  private var composerRemoveFailures = 0
  private(set) var composerWaitCancelled = false
  var isComposerListPaused: Bool { !pending.isEmpty && paused.contains("composer.list") }
  private(set) var composerRemovals: [[String]] = []
  /// Each entry is `[commentID, commentText]`.
  private(set) var composerUpdates: [[String]] = []
  private var composerUpdateFailures = 0
  private(set) var requests: [String] = []
  var fileRequests: [String] { requests.filter { $0.hasPrefix("files.") } }
  var snippetRequests: [String] { requests.filter { $0.hasPrefix("snippets.") } }
  private var watchRevision: UInt64 = 0
  private var searchPage: [[String: Any]] = []
  private var indexRoot = "/"
  private var indexCursor: UInt64 = 1
  private var indexChangeQueue: [[String: Any]] = []
  private var watchCancelled = false
  private(set) var watchedFiles: [String] = []
  private var failFirstSearch: Bool
  private var toolSnapshots: [String: RemoteToolSnapshotEvent] = [:]
  private(set) var toolsRevision: UInt64 = 0
  private(set) var toolsWaitCount = 0
  private(set) var toolsWaitTerminalIDs: [String] = []
  private var toolsWaitTimeouts = 0
  private var toolReadsDisconnected = false
  private(set) var failedToolReads = 0

  /// Makes the server.info this owner answers advertise these change domains.
  func advertiseChangeDomains(_ domains: [String]) async { await session.advertiseChangeDomains(domains) }

  /// The next `count` tools waits end as the server's own timeout does: no change, same revision.
  func timeOutToolsWaits(_ count: Int) { toolsWaitTimeouts = count }

  func failNextServerInfo(with error: Error) async { await session.failNextServerInfo(with: error) }

  func setToolReadsDisconnected(_ disconnected: Bool) {
    toolReadsDisconnected = disconnected
  }

  private func indexRecord(_ file: String, body: String) -> [String: Any] {
    ["p": String(file.dropFirst(indexRoot.count + 1)), "k": "file", "s": body.utf8.count]
  }

  /// What the next `files.index.changes` poll answers: the owner's disk changed under the root.
  func publishIndexChange(adding added: [String] = [], removing removed: [String] = [], reset: Bool = false) {
    for path in added { files[path] = "owner" }
    for path in removed { files[path] = nil }
    indexCursor += 1
    indexChangeQueue.append([
      "generation": "gen", "cursor": indexCursor, "reset": reset,
      "upserts": added.map { indexRecord($0, body: "owner") },
      "removes": removed.map { String($0.dropFirst(indexRoot.count + 1)) }, "limited": [],
    ])
  }

  func removeTools(for paneID: String) {
    toolSnapshots.removeValue(forKey: paneID)
    toolsRevision += 1
  }

  private var unreachable = false

  /// Every later request fails at the transport, like a server whose host went away.
  func setUnreachable() { unreachable = true }

  private var toolReplyEpoch: String?
  private var refusedToolPath: String?
  private(set) var toolActions: [RemoteToolActionRequest] = []
  private(set) var toolReadPanes: [String] = []
  var toolRequests: [String] { requests.filter { $0.hasPrefix("tools.") } }

  func publishTools(_ snapshot: RemoteToolSnapshotEvent) {
    toolSnapshots[snapshot.address.paneContentID] = snapshot
    toolsRevision += 1
  }

  func refuseToolOpen(_ path: String) { refusedToolPath = path }

  func replaceToolReplyEpoch(_ epoch: String) { toolReplyEpoch = epoch }

  init(
    replies: [SessionPersistenceTransport.Reply],
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    files: [String: String] = [:], paused: Set<String> = [], failFirstSearch: Bool = false,
    snippetTitle: String? = nil, sshOwner: OwnerPaneService? = nil, sshGit: GitOwnerFixture? = nil
  ) {
    self.identity = identity
    self.session = SessionPersistenceTransport(
      replies: replies, identity: identity, snippetTitle: snippetTitle)
    self.sshOwner = sshOwner
    self.sshGit = sshGit
    self.files = files
    self.paused = paused
    self.failFirstSearch = failFirstSearch
  }

  private var missingFilesAreNotFound = false

  /// Like the server, answer `files.stat` and `files.read` for an unknown path with `not_found`.
  func reportMissingFilesAsNotFound() { missingFilesAreNotFound = true }

  /// `link` leaves every root: stat and read refuse it, and `files.resolve` names `target`.
  func addEscapingLink(_ link: String, to target: String, kind: String = "file") {
    escapingLinks[link] = (target, kind)
  }
  private var escapingLinks: [String: (target: String, kind: String)] = [:]

  /// `link` is refused like an escaping link, but the owner cannot resolve it.
  func addUnresolvableLink(_ link: String) { unresolvableLinks.insert(link) }
  private var unresolvableLinks: Set<String> = []

  func notifyFileChange() { watchRevision += 1 }

  func addFile(_ path: String) { files[path] = "owner" }

  /// `files.list` shows only files unless a folder is named here.
  func addDirectory(_ path: String) { directories.insert(path) }

  /// Serves `path` like the server does for copies: honours offset and max_bytes, with a 64-hex revision.
  func serveCopyReads(of path: String) { copyReadPaths.insert(path) }

  func pausePreviewRead() { paused.insert("files.read") }
  var isPreviewReadPaused: Bool { !pending.isEmpty && paused.contains("files.read") }

  func waitForPausedPreviewRead() async -> Bool {
    for _ in 0..<200 {
      if isPreviewReadPaused { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func changeFile(_ path: String, to text: String) {
    files[path] = text
    notifyFileChange()
  }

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

  func waitForComposer(_ predicate: @Sendable (isolated FilesOwnerFixture) -> Bool) async throws {
    for _ in 0..<250 {
      if predicate(self) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for the fixture's composer request")
  }

  func pauseToolActions() { paused.insert("tools.action") }

  func waitForToolAction() async throws -> Bool {
    for _ in 0..<200 {
      if requests.contains("tools.action") { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func pauseComposerList() { paused.insert("composer.list") }
  func pauseComposerRemoval() { paused.insert("composer.remove") }
  func failNextComposerRemoval() { composerRemoveFailures += 1 }
  func failNextComposerUpdate() { composerUpdateFailures += 1 }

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
    if unreachable { throw ServerServiceError.transport(ECONNREFUSED) }
    if let sshGit, method == "server.info" || method.hasPrefix("ssh.git.") {
      return try await sshGit.exchange(request, timeout: timeout)
    }
    let waitsForSSH = method == "changes.wait"
      && (call["payload"] as? [String: Any])?["domains"] as? [String] == ["sshConnections"]
    if let sshOwner, method == "server.info" || method.hasPrefix("ssh.") || waitsForSSH {
      return try await sshOwner.exchange(request, timeout: timeout)
    }
    if method.hasPrefix("tools.") {
      if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
      return try exchangeTool(method, call: call)
    }
    if method.hasPrefix("composer.") {
      return try await exchangeComposer(method, call: call)
    }
    if method == "changes.wait",
      let payload = call["payload"] as? [String: Any],
      payload["domains"] as? [String] == ["tools"]
    {
      toolsWaitCount += 1
      toolsWaitTerminalIDs.append(payload["toolsTerminalID"] as? String ?? "")
      let after = (payload["toolsAfter"] as? UInt64)
        ?? (payload["toolsAfter"] as? Int).map(UInt64.init) ?? 0
      if toolsRevision <= after, toolsWaitTimeouts > 0 {
        toolsWaitTimeouts -= 1
        try await Task.sleep(for: .milliseconds(5))
      } else {
        while toolsRevision <= after { try await Task.sleep(for: .milliseconds(5)) }
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
          "result": ["toolsRevision": toolsRevision],
          "identity": ["serverID": identity.serverID, "epoch": toolReplyEpoch ?? identity.epoch],
        ],
      ])
    }
    if method == "changes.wait",
      let payload = call["payload"] as? [String: Any],
      payload["domains"] as? [String] == ["composer"]
    {
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      do {
        while composerRevision <= after { try await Task.sleep(for: .milliseconds(10)) }
      } catch {
        composerWaitCancelled = true
        throw error
      }
      return try composerReply(call, revision: composerRevision, result: [:])
    }
    guard method.hasPrefix("files.") else {
      return try await session.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    if paused.contains(method) {
      await withCheckedContinuation { pending.append($0) }
      if method == "files.read" { try Task.checkCancellation() }
    }
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    if method == "files.resolve" {
      let path = try XCTUnwrap(payload["path"] as? String)
      guard let link = escapingLinks[path] else { return try remoteError("not_found", call: call) }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
          "result": ["path": link.target, "kind": link.kind], "identity": owner,
        ],
      ])
    }
    let root = try XCTUnwrap(payload["root"] as? String)
    let result: Any
    switch method {
    case "files.list":
      let path = try XCTUnwrap(payload["path"] as? String)
      let noise = Set(try XCTUnwrap(payload["noise"] as? [String]))
      let entries: [[String: Any]] = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard (file as NSString).deletingLastPathComponent == path,
          !noise.contains((file as NSString).lastPathComponent)
        else { return nil }
        return [
          "name": (file as NSString).lastPathComponent, "kind": "file", "size": body.utf8.count,
        ]
      }
      let folders: [[String: Any]] = directories.sorted()
        .filter {
          ($0 as NSString).deletingLastPathComponent == path
            && !noise.contains(($0 as NSString).lastPathComponent)
        }
        .map { ["name": ($0 as NSString).lastPathComponent, "kind": "directory", "size": 0] }
      result = ["entries": folders + entries, "limited": false, "token": "", "pages": 0]
    case "files.index.open":
      if failFirstSearch {
        failFirstSearch = false
        throw ServerServiceError.disconnected
      }
      indexRoot = root
      indexChangeQueue.removeAll()
      let noise = Set(try XCTUnwrap(payload["noise"] as? [String]))
      searchPage = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard file.hasPrefix(root + "/"), noise.isDisjoint(with: (file as NSString).pathComponents)
        else { return nil }
        return indexRecord(file, body: body)
      }
      result = [
        "generation": "gen", "cursor": indexCursor, "token": "search", "pages": 1,
        "total": searchPage.count, "limited": [], "watching": true, "skipped": 0, "depth": 1,
        "elapsed": 1,
      ]
    case "files.index.changes":
      while indexChangeQueue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
      result = indexChangeQueue.removeFirst()
    case "files.page":
      result = searchPage
    case "files.watch":
      if let path = payload["path"] as? String { watchedFiles.append(path) }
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
      if escapingLinks[path] != nil || unresolvableLinks.contains(path) {
        return try remoteError("invalid_path", call: call)
      }
      if missingFilesAreNotFound, files[path] == nil {
        return try remoteError("not_found", call: call)
      }
      let data = Data(try XCTUnwrap(files[path]).utf8)
      if method == "files.read", copyReadPaths.contains(path) {
        let offset = payload["offset"] as? Int ?? 0
        let limit = payload["max_bytes"] as? Int ?? data.count
        let slice = data.dropFirst(offset).prefix(limit)
        result = [
          "kind": "file", "size": data.count, "offset": offset, "data": Data(slice).base64EncodedString(),
          "revision": String(repeating: "a", count: 64), "hasMore": offset + slice.count < data.count,
        ]
      } else if method == "files.read" {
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

  private func remoteError(_ code: String, call: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "error": ["code": code, "message": ""],
        "identity": ["serverID": identity.serverID, "epoch": identity.epoch],
      ],
    ])
  }

  private func exchangeComposer(_ method: String, call: [String: Any]) async throws -> Data {
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let tabID = try XCTUnwrap(payload["workspaceTabID"] as? String)
    switch method {
    case "composer.list":
      let snapshot = try composerComments[tabID, default: []].map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
      let revision = composerRevision
      if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
      return try composerReply(call, revision: revision, result: ["comments": snapshot])
    case "composer.add":
      let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(payload["comment"]))
      let comment = try JSONDecoder().decode(ServerComposerComment.self, from: data)
      composerAdds.append(comment)
      composerComments[tabID, default: []].append(comment)
    case "composer.update":
      let id = try XCTUnwrap(payload["commentID"] as? String)
      let text = try XCTUnwrap(payload["commentText"] as? String)
      composerUpdates.append([id, text])
      if composerUpdateFailures > 0 {
        composerUpdateFailures -= 1
        throw ServerServiceError.disconnected
      }
      if let index = composerComments[tabID, default: []].firstIndex(where: { $0.id == id }) {
        var wire = try XCTUnwrap(
          JSONSerialization.jsonObject(with: JSONEncoder().encode(composerComments[tabID]?[index]))
            as? [String: Any])
        wire["commentText"] = text
        composerComments[tabID]?[index] = try JSONDecoder().decode(
          ServerComposerComment.self, from: JSONSerialization.data(withJSONObject: wire))
      }
    case "composer.remove":
      let ids = try XCTUnwrap(payload["commentIDs"] as? [String])
      composerRemovals.append(ids)
      if composerRemoveFailures > 0 {
        composerRemoveFailures -= 1
        throw ServerServiceError.disconnected
      }
      if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
      composerComments[tabID, default: []].removeAll { ids.contains($0.id) }
    default:
      throw ServerServiceError.unsupported
    }
    composerRevision += 1
    return try composerReply(call, revision: composerRevision, result: ["changed": true])
  }

  private func composerReply(
    _ call: [String: Any], revision: UInt64, result: [String: Any]
  ) throws -> Data {
    let owner = ["serverID": identity.serverID, "epoch": identity.epoch]
    XCTAssertEqual(call["identity"] as? [String: String], owner)
    return try JSONSerialization.data(withJSONObject: [
      "type": "service", "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": revision,
        "result": result, "identity": owner,
      ],
    ])
  }

  private func exchangeTool(_ method: String, call: [String: Any]) throws -> Data {
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let terminal = try XCTUnwrap(payload["terminalID"] as? String)
    let result: [String: Any]
    switch method {
    case "tools.read":
      toolReadPanes.append(terminal)
      if toolReadsDisconnected {
        failedToolReads += 1
        throw ServerServiceError.disconnected
      }
      if let snapshot = toolSnapshots[terminal] {
        result = [
          "terminalID": terminal, "state": "available",
          "incarnation": snapshot.address.remoteCapabilitySessionID,
          "toolsRevision": toolsRevision,
          "snapshot": try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)),
        ]
      } else {
        result = ["terminalID": terminal, "state": "unavailable", "toolsRevision": toolsRevision]
      }
    case "tools.action":
      let action = try XCTUnwrap(payload["action"])
      let decoded = try JSONDecoder().decode(
        RemoteToolActionRequest.self, from: JSONSerialization.data(withJSONObject: action))
      XCTAssertEqual(terminal, decoded.address.paneContentID)
      XCTAssertEqual(payload["incarnation"] as? String, decoded.address.remoteCapabilitySessionID)
      if let refusedToolPath, decoded.absoluteRemotePath == refusedToolPath {
        throw ServerServiceError.remote(code: "tool_action_failed", message: "")
      }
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
