import CryptoKit
import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage
import ObjectiveC
import XCTest

/// What the server writes on a pane row when a connection changes. Each Mac's test store is a sink.
@MainActor
final class SSHRowSinks {
  typealias Sink = @MainActor (String, ServerSSHConnectionResource, SSHConnectionRowState) -> Void
  private var sinks: [Sink] = []

  func add(_ sink: @escaping Sink) { sinks.append(sink) }

  func write(_ rows: [(paneID: String, resource: ServerSSHConnectionResource, state: SSHConnectionRowState)]) {
    for row in rows { for sink in sinks { sink(row.paneID, row.resource, row.state) } }
  }
}

actor OwnerPaneService: ServerServiceTransport {
  nonisolated let rowSinks = SSHRowSinks()
  static let profileID = UUID()
  static let connectionID = UUID().uuidString
  static let generation = UUID().uuidString
  let identity: ServerIdentity
  private(set) var methods: [String] = []
  let layout: SessionPersistenceTransport
  private(set) var activityWaits = 0
  private(set) var pendingActivityWaits = 0
  private let advertisesActivity: Bool
  private let advertisesSessionStream: Bool
  private var activityRevision: UInt64 = 1
  private var terminalPolicy: String?
  private var terminalPolicyRevision: UInt64 = 1
  private var programs: [TerminalProgram]?
  private(set) var terminalPolicyWaits = 0
  private var notifications: [[String: Any]] = []
  private(set) var connected = 0
  private(set) var closed = 0
  private(set) var connectionReads = 0
  private(set) var helperRetries = 0
  private(set) var profileReads = 0
  private let listsProfiles: Bool
  private var omittedMethods: Set<String>

  private struct Operation {
    let method: String
    var input = Data()
    var output: Data?
  }
  private var operations: [String: Operation] = [:]
  /// The latest connection; earlier ones stay readable and closable by ID.
  private var connection: ServerSSHConnectionResource?
  private var connections: [String: ServerSSHConnectionResource] = [:]
  private(set) var closedConnectionIDs: Set<String> = []
  private var simulatedClose = false
  private var sshRevision: UInt64 = 1
  private var holdsSSHWaits = false
  private(set) var pendingSSHWaits = 0
  private(set) var completedSSHWaits = 0
  private var paneBindings: [String: ServerSSHConnectionResource] = [:]
  private var connectionState = "connected"
  private var helperState = "ready"
  private var milestones: [String] = []
  private var holdReconnectProgress = false
  private var exitCode: Int?
  private var missingReconnectProfile = false

  private var profileName = "Fixture owner"
  func renameProfile(_ name: String) { profileName = name }

  func setMissingReconnectProfile(_ missing: Bool) { missingReconnectProfile = missing }

  /// After a server restart a pane's connection is lost but still names the epoch that created it.
  private var previousEpoch: (connectionID: String, owner: ServerIdentity)?
  func publishLostByRestart() async {
    previousEpoch = (Self.connectionID, ServerIdentity(serverID: identity.serverID, epoch: "previous-epoch"))
    await publishSSH(state: "lost", milestones: [])
  }
  func driveReconnectProgress() { holdReconnectProgress = true }

  func holdSSHWaits() { holdsSSHWaits = true }
  func releaseSSHWaits() { holdsSSHWaits = false }

  func publishSSH(
    state: String, helper: String = "ready", milestones: [String], exitCode: Int? = nil
  ) async {
    setSSH(state: state, helper: helper, milestones: milestones, exitCode: exitCode)
    await writeRows()
  }

  private func setSSH(state: String, helper: String = "ready", milestones: [String], exitCode: Int? = nil) {
    self.exitCode = exitCode
    connectionState = state
    helperState = helper
    self.milestones = milestones
    sshRevision += 1
  }

  /// The row each bound pane shows for its connection, as the server's row writer produces it.
  private func writeRows() async {
    let rows = paneBindings.map { paneID, resource in
      let state = ServerSSHConnectionSnapshot.State(
        rawValue: simulatedClose || closedConnectionIDs.contains(resource.connectionID)
          ? "disconnected" : connectionState) ?? .connected
      let error = state == .failed ? "process_exited" : state == .lost ? "server_restarted" : nil
      var shown = resource
      if let previousEpoch, resource.connectionID == previousEpoch.connectionID {
        shown = ServerSSHConnectionResource(
          owner: previousEpoch.owner, connectionID: resource.connectionID,
          generation: resource.generation, terminalID: resource.terminalID,
          profileID: resource.profileID, profileRevision: resource.profileRevision)
      }
      return (paneID, shown, SSHConnectionRowState(state: state, exitCode: exitCode, error: error))
    }
    await rowSinks.write(rows)
    for row in rows {
      await layout.writeServerKeys(paneID: row.0, resource: row.1, state: row.2)
    }
  }
  /// Set when a connection starts, as the owner records the profile's launch.
  private var lastLaunchAttemptAt: Date?
  private let readyHelper: Bool
  private let reportsCWD: Bool
  private var heldFileRequest: (method: String, root: String)?
  private var heldIndexRoot: String?
  /// What the helper's file index saw, as `open:/root`, `page:/root` and `refresh:/root`.
  private(set) var indexRequests: [String] = []
  /// The files the helper index holds below any root.
  private var indexedFiles = ["notes.txt", "other.txt"]
  /// The kinds of the indexed files that are not plain files.
  private var indexedKinds: [String: String] = [:]
  private var indexOpens = 0
  /// The open reply says the helper watches the folder, and `ssh.files.index.changes` answers `indexChanges`.
  private var indexWatching = false
  private var indexChanges: [[String: Any]] = []
  private var indexCursor: UInt64 = 1
  /// The roots the helper was asked to watch, in order.
  private(set) var watchedRoots: [String] = []
  /// The `noise` of each `ssh.files.watch` poll.
  private(set) var watchedNoise: [[String]] = []
  private var indexNoise: [String] = []
  private var watchPosition: UInt64 = 1
  private var watchChangedDirectories: [String] = []
  private var watchChangedPaths: [String] = []
  private var fileSearchCWD = "/srv/app"
  private var capturedFileRoot: String?
  private var missingFilePath: String?
  private var statKinds: [String: String] = [:]
  private var statErrors: [String: String] = [:]
  private var linkTargets: [String: (path: String, kind: String)] = [:]
  private var directories: Set<String> = []
  private var resolveErrors: [String: String] = [:]
  private var fileSearchCWDSequence: UInt64 = 0
  private var pausedFileSearches: [CheckedContinuation<Void, Never>] = []
  var isFileSearchPaused: Bool { !pausedFileSearches.isEmpty }

  /// Pauses the helper index's open of this root, the first request of a Files search.
  func holdFileSearch(root: String) { heldIndexRoot = root }

  func holdPreviewRead(root: String) { heldFileRequest = ("fs.read", root) }

  func holdTreeList(root: String) { heldFileRequest = ("fs.list", root) }

  func allowCapturedFileReads(root: String) { capturedFileRoot = root }

  func removePreviewFile(_ path: String) { missingFilePath = path }

  func setStatKind(_ path: String, _ kind: String) { statKinds[path] = kind }

  func failStat(_ path: String, code: String) { statErrors[path] = code }

  func addDirectory(_ path: String) { directories.insert(path) }

  /// What `fs.resolve` answers for a link. Anything else gets an old helper's answer.
  func setLink(_ path: String, to target: String, kind: String = "file") {
    statKinds[path] = "symlink"
    linkTargets[path] = (target, kind)
  }

  func failResolve(_ path: String, code: String) { resolveErrors[path] = code }

  func setIndexWatching(_ watching: Bool) { indexWatching = watching }

  func setIndexedFiles(_ files: [String], kinds: [String: String] = [:]) {
    indexedFiles = files
    indexedKinds = kinds
  }

  /// The next `ssh.files.watch` poll answers that these folders (tree view) or these paths (paths view),
  /// relative to the root, changed.
  func publishWatchChange(directories: [String] = [], paths: [String] = []) {
    watchPosition += 1
    watchChangedDirectories = directories
    watchChangedPaths = paths
  }

  /// The next `ssh.files.index.changes` answers a delta that adds and removes these files.
  func publishIndexChange(adding added: [String] = [], removing removed: [String] = []) {
    indexCursor += 1
    indexChanges.append([
      "generation": "index-generation", "cursor": indexCursor, "reset": false,
      "upserts": added.map { ["p": $0, "k": "file", "s": 1, "m": 1.0] as [String: Any] },
      "removes": removed, "limited": [String](),
    ])
  }

  func reportFileSearchCWD(_ path: String) {
    fileSearchCWD = path
    fileSearchCWDSequence += 1
    sshRevision += 1
  }

  func resumeFileSearch() {
    heldFileRequest = nil
    heldIndexRoot = nil
    pausedFileSearches.forEach { $0.resume() }
    pausedFileSearches.removeAll()
  }
  private let copyBytes: Data?
  private let changeDuringCopy: Bool
  /// The copy source changes once its bytes have been read, whatever the chunk size.
  private var copyBytesServed = false
  private(set) var fileRequests: [String] = []
  private var uploadSize: Int64 = 0
  private var uploadDestination = ""
  private var uploadBasename = ""
  private var uploadBody = Data()
  private(set) var uploads: [String] = []
  private(set) var completedUploads: [Data] = []
  /// The destination of each upload or same-owner copy that began, marked when it is quiet.
  private(set) var transferBegins: [String] = []
  private let uploadID = "ffe71f9d-f67f-468a-8d99-4d577aacf454"
  static let helperID = "89113c31-b83b-4448-bd93-2cc652b6d084"
  private var helperID = OwnerPaneService.helperID
  private var toolSnapshot: RemoteToolSnapshotEvent?
  private(set) var toolActions: [RemoteToolActionRequest] = []

  func publishTools(_ snapshot: RemoteToolSnapshotEvent) {
    helperID = snapshot.address.remoteCapabilitySessionID
    toolSnapshot = snapshot
    sshRevision += 1
  }
  private let pauseCloseReply: Bool
  private let liveLayout: Bool
  private var closeReply: CheckedContinuation<Void, Never>?
  var hasHeldCloseReply: Bool { closeReply != nil }

  init(
    rows: SessionRowSnapshot, pauseCloseReply: Bool = false, liveLayout: Bool = true,
    listsProfiles: Bool = false, omittedMethods: Set<String> = [], epoch: String = "remote-epoch",
    readyHelper: Bool = false, serverID: String = "remote-owner",
    copyBytes: Data? = nil, changeDuringCopy: Bool = false, reportsCWD: Bool = false,
    advertisesActivity: Bool = false, advertisesSessionStream: Bool = true,
    programs: [TerminalProgram]? = nil
  ) {
    self.programs = programs
    self.advertisesActivity = advertisesActivity
    self.advertisesSessionStream = advertisesSessionStream
    self.reportsCWD = reportsCWD
    identity = ServerIdentity(serverID: serverID, epoch: epoch)
    self.copyBytes = copyBytes
    self.changeDuringCopy = changeDuringCopy
    self.listsProfiles = listsProfiles
    self.readyHelper = readyHelper
    if readyHelper {
      let persisted = Self.persistedResource(owner: identity)
      connection = persisted
      connections[persisted.connectionID] = persisted
      if let pane = rows.paneTabs.first(where: { $0.kind == "sshTerminal" }) {
        paneBindings[pane.id] = persisted
      }
    }
    self.omittedMethods = omittedMethods
    self.pauseCloseReply = pauseCloseReply
    self.liveLayout = liveLayout
    let replies: [SessionPersistenceTransport.Reply] = [
      .layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: liveLayout ? 0 : nil),
    ]
    layout = SessionPersistenceTransport(replies: replies, identity: identity)
  }

  static func persistedResource(owner: ServerIdentity) -> ServerSSHConnectionResource {
    ServerSSHConnectionResource(
      owner: owner, connectionID: connectionID, generation: generation,
      terminalID: "ssh-\(connectionID)",
      profileID: profileID.uuidString, profileRevision: 1)
  }

  func omitClose() { omittedMethods.insert("ssh.close") }


  func simulateClosedConnection() async {
    closed += 1
    simulatedClose = true
    sshRevision += 1
    await writeRows()
  }

  func resumeCloseReply() {
    closeReply?.resume()
    closeReply = nil
  }

  static func info(liveLayout: Bool = true) -> [String: Any] {
    [
      "hostname": "owner", "home": "/owner", "os": "darwin", "hostDefaults": true,
      "sessionLayoutCleanup": liveLayout,
      "methods": Array(
        ServerSessionService.methods.union([
          "ssh.profiles.read", "ssh.connections.read", "ssh.connections.operation", "ssh.connections.list",
          "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
          "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
          "ssh.tools.read", "ssh.close", "changes.wait", "relay.open",
          "terminal.acknowledge_program_status",
        ])),
    ]
  }

  func invalidateActivity() { activityRevision += 1 }

  /// The owner publishes `when_last_pane_exits`. Once set, `server.info` reports it and announces the domain.
  func publishTerminalPolicy(_ policy: String, programs: [TerminalProgram]? = nil) {
    if terminalPolicy != nil { terminalPolicyRevision += 1 }
    terminalPolicy = policy
    if let programs { self.programs = programs }
  }

  struct ProgramStatusAcknowledgement: Equatable, Sendable {
    let paneID: String
    let throughUpdatedAt: Int64
  }
  private(set) var programStatusAcknowledgements: [ProgramStatusAcknowledgement] = []
  private var rejectProgramStatusAcknowledgements = false
  func refuseProgramStatusAcknowledgements(_ refuse: Bool = true) {
    rejectProgramStatusAcknowledgements = refuse
  }

  private var rejectNotificationAcknowledgements = false
  func refuseNotificationAcknowledgements() { rejectNotificationAcknowledgements = true }

  func addNotification(
    _ id: String, terminal: String, active: Bool? = nil, body: String = "Finished"
  ) {
    var metadata: [String: Any] = ["producer_kind": "server"]
    if let active {
      metadata["active"] = active
      metadata["tmux_pane_id"] = "%7"
    }
    notifications.insert([
      "id": id, "occurredAt": "2026-11-29T00:00:00.000Z", "category": "terminal",
      "eventType": "terminal.notification", "severity": "info", "status": "succeeded",
      "summary": "Done", "message": body, "attentionState": "unread",
      "context": ["paneID": terminal, "scopeID": terminal, "paneKind": "terminal", "scopeType": "pane"],
      "metadata": metadata,
    ], at: 0)
    activityRevision += 1
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let call = try XCTUnwrap(jsonObject(request)["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    methods.append(method)
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    if method == "activity.acknowledge_terminal_notifications" {
      if rejectNotificationAcknowledgements { throw ServerServiceError.disconnected }
      XCTAssertEqual(call["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
      let pane = try XCTUnwrap(payload["paneID"] as? String)
      let through = try XCTUnwrap(payload["throughID"] as? String)
      if let index = notifications.firstIndex(where: {
        $0["id"] as? String == through && ($0["context"] as? [String: String])?["paneID"] == pane
      }) {
        for i in index..<notifications.count
        where (notifications[i]["context"] as? [String: String])?["paneID"] == pane {
          notifications[i]["attentionState"] = "cleared"
        }
        activityRevision += 1
      }
      return try serviceResponse(call, owner: identity, result: [:], revision: activityRevision)
    }
    if method == "terminal.acknowledge_program_status" {
      if rejectProgramStatusAcknowledgements { throw ServerServiceError.disconnected }
      let panes = try XCTUnwrap(payload["panes"] as? [[String: Any]])
      programStatusAcknowledgements += try panes.map {
        ProgramStatusAcknowledgement(
          paneID: try XCTUnwrap($0["paneID"] as? String),
          throughUpdatedAt: try XCTUnwrap($0["throughUpdatedAt"] as? Int64))
      }
      return try serviceResponse(call, owner: identity, result: [:], revision: activityRevision)
    }
    if method == "changes.wait", payload["domains"] as? [String] == ["terminalPolicy"] {
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      terminalPolicyWaits += 1
      while terminalPolicyRevision == after { try await Task.sleep(for: .milliseconds(5)) }
      return try serviceResponse(call, owner: identity, result: [:], revision: terminalPolicyRevision)
    }
    if method == "activity.history" {
      let offset = try XCTUnwrap(payload["offset"] as? Int)
      let limit = try XCTUnwrap(payload["limit"] as? Int)
      XCTAssertEqual((payload["filter"] as? [String: String])?["eventType"], "terminal.notification")
      let page = Array(notifications.dropFirst(offset).prefix(limit))
      return try serviceResponse(call, owner: identity, result: [
        "events": page, "nextOffset": offset + page.count,
        "hasMore": offset + page.count < notifications.count,
      ], revision: activityRevision)
    }
    if method == "changes.wait", payload["domains"] as? [String] == ["activity"] {
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      activityWaits += 1
      pendingActivityWaits += 1
      defer { pendingActivityWaits -= 1 }
      while activityRevision == after { try await Task.sleep(for: .milliseconds(10)) }
      return try serviceResponse(call, owner: identity, result: [:], revision: activityRevision)
    }
    if method == "changes.wait", payload["domains"] as? [String] == ["sshConnections"] {
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      pendingSSHWaits += 1
      defer { pendingSSHWaits -= 1 }
      while holdsSSHWaits || sshRevision == after { try await Task.sleep(for: .milliseconds(10)) }
      completedSSHWaits += 1
      return try serviceResponse(call, owner: identity, result: [:], revision: sshRevision)
    }
    if method == "ssh.connections.list" {
      connectionReads += 1
      return try serviceResponse(call, owner: identity, result: [
        "connections": paneBindings.values.map { try snapshot(of: $0) },
      ], revision: sshRevision)
    }
    if method.hasPrefix("session.") || method == "changes.wait" {
      return try await layout.exchange(request, timeout: timeout)
    }

    if method.hasPrefix("ssh.files.index.") {
      return try serviceResponse(
        call, owner: identity, rawResult: try await filesIndex(method, payload))
    }
    if method == "ssh.files.watch" {
      return try serviceResponse(call, owner: identity, rawResult: try await filesWatch(payload))
    }
    let result: [String: Any]
    if method == "server.info" {
      var info = Self.info(liveLayout: liveLayout)
      var advertised = Set(info["methods"] as? [String] ?? [])
      if advertisesActivity {
        advertised.formUnion(["activity.history", "changes.wait"])
      }
      if advertisesSessionStream { advertised.insert(ServerSessionStream.method) }
      if readyHelper {
        advertised.formUnion([
          "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit",
          "ssh.upload.cancel", "ssh.upload.release",
        ])
        advertised.formUnion(ForwardedFilesRuntime.sshSearchMethods)
      }
      if listsProfiles {
        advertised.formUnion(["ssh.profiles.list", "ssh.profiles.update"])
      }
      info["methods"] = Array(advertised.subtracting(omittedMethods))
      if let terminalPolicy {
        info["whenLastPaneExits"] = terminalPolicy
        info["changeDomains"] = ["terminalPolicy"]
      }
      if let programs {
        info["programs"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(programs))
      }
      result = info
    } else {
      XCTAssertEqual(
        call["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
      switch method {
      case "ssh.retry_remote_helper":
        let resource = try knownConnection(payload)
        helperRetries += 1
        // Like the owner: only a helper that gave up restarts.
        if helperState == "unavailable" { setSSH(state: "connected", milestones: []) }
        result = try snapshot(of: resource)
      case "ssh.connections.read":
        connectionReads += 1
        result = try snapshot(of: knownConnection(payload))
      case "ssh.tools.read":
        _ = try knownConnection(payload)
        guard payload["sessionID"] as? String == helperID else {
          throw ServerServiceError.staleIdentity
        }
        let read = ServerSSHToolRead(snapshot: toolSnapshot)
        result = try jsonObject(JSONEncoder().encode(read))
      case "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel", "ssh.upload.release":
        result = try upload(method, payload)
      case "ssh.profiles.list", "ssh.profiles.read":
        // The client reads profiles in one RPC; only oversized replies use the exchange.
        let profile = try JSONSerialization.jsonObject(
          with: JSONEncoder().encode(SSHProfileReadResult.valid(fixtureProfile())))
        if method == "ssh.profiles.list" {
          result = ["profiles": [profile]]
        } else {
          profileReads += 1
          XCTAssertEqual(payload["id"] as? String, Self.profileID.uuidString)
          result = ["profile": profile]
        }
      case "ssh.exchange.begin":
        let id = UUID().uuidString
        let operation = Operation(method: try XCTUnwrap(payload["method"] as? String))
        operations[id] = operation
        result = receipt(id, operation)
      default:
        guard method.hasPrefix("ssh.exchange.") else { throw ServerServiceError.unsupported }
        let id = try XCTUnwrap(payload["id"] as? String)
        var operation = try XCTUnwrap(operations[id])
        switch method {
        case "ssh.exchange.append":
          operation.input.append(
            try XCTUnwrap(
              Data(base64Encoded: try XCTUnwrap(payload["data"] as? String))))
          operations[id] = operation
          result = receipt(id, operation)
        case "ssh.exchange.submit":
          operation.output = try submit(id, operation)
          operations[id] = operation
          result = receipt(id, operation)
        case "ssh.exchange.status":
          result = receipt(id, operation)
        case "ssh.exchange.page":
          let output = try XCTUnwrap(operation.output)
          if pauseCloseReply, operation.method == "ssh.close" {
            await withCheckedContinuation { closeReply = $0 }
          }
          if operation.method == "ssh.files.request",
            let input = try? jsonObject(operation.input),
            let data = (input["payload"] as? String).flatMap({ Data(base64Encoded: $0) }),
            let request = try? jsonObject(data),
            let held = heldFileRequest,
            request["method"] as? String == held.method, request["root"] as? String == held.root
          {
            await withCheckedContinuation { pausedFileSearches.append($0) }
          }
          let offset = try XCTUnwrap(payload["offset"] as? Int)
          let end = min(offset + 32_768, output.count)
          let page = output.subdata(in: offset..<end)
          result = [
            "id": id, "offset": offset, "size": output.count, "data": page.base64EncodedString(),
          ]
        case "ssh.exchange.release":
          operations[id] = nil
          result = receipt(id, operation)
        default:
          throw ServerServiceError.unsupported
        }
      }
    }
    return try serviceResponse(call, owner: identity, result: result)
  }

  private func fixtureProfile() throws -> SSHProfile {
    try SSHProfile(
      id: Self.profileID, profileRevision: 1, displayName: profileName,
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date(),
      lastLaunchAttemptAt: lastLaunchAttemptAt)
  }

  private func submit(_ id: String, _ operation: Operation) throws -> Data {
    let input = try jsonObject(operation.input)
    switch operation.method {
    case "ssh.tools.action":
      let resource = try knownConnection(input)
      XCTAssertEqual(input["sessionID"] as? String, helperID)
      let payload = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(input["payload"] as? String)))
      let action = try JSONDecoder().decode(RemoteToolActionRequest.self, from: payload)
      XCTAssertEqual(action.address.paneContentID, resource.terminalID)
      XCTAssertEqual(action.address.remoteCapabilitySessionID, helperID)
      toolActions.append(action)
      return try JSONEncoder().encode(RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool, requestID: .init(rawValue: "tool-action"), sequence: 1,
        messageKind: .response, payload: Data(#"{"status":"ok"}"#.utf8)))
    case "ssh.files.request":
      return try files(input)
    case "ssh.upload.home":
      XCTAssertEqual(input["connectionID"] as? String, connection?.connectionID)
      XCTAssertEqual(input["sessionID"] as? String, Self.helperID)
      return try JSONSerialization.data(withJSONObject: ["home": "/ssh-home"])
    case "ssh.upload.begin":
      return try JSONSerialization.data(withJSONObject: upload(operation.method, input))
    case "ssh.copy.begin":
      let directory = try XCTUnwrap(input["directory"] as? String)
      transferBegins.append(directory + (input["quiet"] as? Bool == true ? " quiet" : ""))
      throw ServerServiceError.unsupported
    case "ssh.close":
      let target = try knownConnection(input)
      closed += 1
      closedConnectionIDs.insert(target.connectionID)
      return try JSONSerialization.data(withJSONObject: snapshot(of: target))
    default:
      throw ServerServiceError.unsupported
    }
  }

  /// What the server does for `ssh.connect_profile` once it has made the pane: it starts the connection.
  func connectFromServer(paneID: String) async throws -> ServerSSHConnectionResource {
    _ = try createSSHConnection(paneID: paneID, operationID: nil)
    await writeRows()
    return try XCTUnwrap(paneBindings[paneID])
  }

  /// What the server does for `ssh.reconnect`: a down connection is replaced by a new attempt in the
  /// same pane. Any other state is a no-op, and nil is returned.
  func reconnectFromServer(
    paneID: String, expectedGeneration: String?
  ) async throws -> ServerSSHConnectionResource? {
    if missingReconnectProfile {
      throw ServerServiceError.remote(code: "profile_not_found", message: "The saved profile is unavailable.")
    }
    let old = try XCTUnwrap(paneBindings[paneID])
    XCTAssertEqual(expectedGeneration, old.generation)
    XCTAssertTrue(simulatedClose || ["failed", "lost", "disconnected"].contains(connectionState))
    closedConnectionIDs.insert(old.connectionID)
    simulatedClose = false
    connectionState = holdReconnectProgress ? "accepted" : "connected"
    milestones = ["connecting"]
    exitCode = nil
    _ = try createSSHConnection(paneID: paneID, operationID: nil, replacing: true)
    await writeRows()
    return paneBindings[paneID]
  }

  /// The first connection of a pane starts as the static one unless it replaces a persisted connection.
  private func createSSHConnection(
    paneID: String, operationID: String?, replacing: Bool = false
  ) throws -> [String: Any] {
    connected += 1
    sshRevision += 1
    lastLaunchAttemptAt = Date()
    let isStatic = connected == 1 && !(replacing && readyHelper)
    let connectionID = isStatic ? Self.connectionID : UUID().uuidString
    let created = ServerSSHConnectionResource(
      owner: identity, connectionID: connectionID,
      generation: isStatic ? Self.generation : UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: Self.profileID.uuidString,
      profileRevision: 1, operationID: operationID)
    connection = created
    connections[connectionID] = created
    paneBindings[paneID] = created
    return try snapshot(of: created)
  }

  private func knownConnection(_ payload: [String: Any]) throws -> ServerSSHConnectionResource {
    let known = try XCTUnwrap(connections[XCTUnwrap(payload["connectionID"] as? String)])
    XCTAssertEqual(payload["generation"] as? String, known.generation)
    return known
  }

  private func snapshot(of resource: ServerSSHConnectionResource) throws -> [String: Any] {
    let isClosed = simulatedClose || closedConnectionIDs.contains(resource.connectionID)
    var shown = resource
    if let previousEpoch, resource.connectionID == previousEpoch.connectionID {
      shown = ServerSSHConnectionResource(
        owner: previousEpoch.owner, connectionID: resource.connectionID,
        generation: resource.generation, terminalID: resource.terminalID,
        profileID: resource.profileID, profileRevision: resource.profileRevision)
    }
    var value: [String: Any] = [
      "resource": try JSONSerialization.jsonObject(with: JSONEncoder().encode(shown)),
      "state": isClosed ? "disconnected" : connectionState,
      "closed": closedConnectionIDs.contains(resource.connectionID),
      "startupMilestones": milestones,
    ]
    if let paneID = paneBindings.first(where: { $0.value == resource })?.key {
      value["paneID"] = paneID
    }
    if let exitCode { value["exitCode"] = exitCode }
    if connectionState == "failed" { value["error"] = "process_exited" }
    if connectionState == "connected", readyHelper || reportsCWD {
      var helper: [String: Any] = [
        "generation": "helper-generation", "sessionID": helperID, "state": helperState,
        "capabilities": ["control", "filesystem.transport"],
      ]
      if reportsCWD {
        helper["cwd"] = [
          "method": "shell.cwd.report", "configurationGeneration": 1,
          "reporterInstanceID": "reporter-1", "reportSequence": fileSearchCWDSequence,
          "shell": "zsh",
          "path": fileSearchCWD,
        ]
      }
      value["helper"] = helper
    }
    return value
  }

  private func upload(_ method: String, _ payload: [String: Any]) throws -> [String: Any] {
    XCTAssertTrue(readyHelper)
    XCTAssertEqual(payload["connectionID"] as? String, connection?.connectionID)
    XCTAssertEqual(payload["generation"] as? String, connection?.generation)
    XCTAssertEqual(payload["sessionID"] as? String, Self.helperID)
    uploads.append(method)
    var state = "receiving"
    var result: [String: Any]?
    if method == "ssh.upload.begin" {
      uploadSize = try XCTUnwrap(payload["expectedSize"] as? Int64)
      uploadDestination = try XCTUnwrap(payload["destination"] as? String)
      transferBegins.append(uploadDestination + (payload["quiet"] as? Bool == true ? " quiet" : ""))
      uploadBasename = try XCTUnwrap(payload["basename"] as? String)
      uploadBody = Data()
    } else {
      XCTAssertEqual(payload["id"] as? String, uploadID)
      switch method {
      case "ssh.upload.append":
        XCTAssertEqual(payload["offset"] as? Int, uploadBody.count)
        uploadBody.append(try XCTUnwrap(Data(base64Encoded: XCTUnwrap(payload["data"] as? String))))
      case "ssh.upload.commit":
        XCTAssertEqual(Int64(uploadBody.count), uploadSize)
        let digest = SHA256.hash(data: uploadBody).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(payload["sha256"] as? String, digest)
        completedUploads.append(uploadBody)
        state = "completed"
        result = [
          "type": "result", "operationID": uploadID, "outcome": "uploaded",
          "basename": uploadBasename, "path": uploadDestination + "/" + uploadBasename,
          "bytes": uploadBody.count,
        ]
      case "ssh.upload.cancel": state = "cancelled"
      case "ssh.upload.release": state = "completed"
      default: throw ServerServiceError.unsupported
      }
    }
    var reply: [String: Any] = [
      "id": uploadID, "state": state, "received": uploadBody.count, "expectedSize": uploadSize,
    ]
    if let result { reply["result"] = result }
    return reply
  }

  /// The owner's `ssh.files.watch` long poll: the baseline, then a change once one is published.
  private func filesWatch(_ payload: [String: Any]) async throws -> Any {
    XCTAssertEqual(payload["connectionID"] as? String, connection?.connectionID)
    XCTAssertEqual(payload["generation"] as? String, connection?.generation)
    XCTAssertEqual(payload["sessionID"] as? String, Self.helperID)
    watchedRoots.append(try XCTUnwrap(payload["root"] as? String))
    watchedNoise.append(try XCTUnwrap(payload["noise"] as? [String]))
    let after = (payload["after"] as? NSNumber)?.uint64Value ?? 0
    for _ in 0..<10 where after != 0 && watchPosition <= after {
      try await Task.sleep(for: .milliseconds(5))
    }
    let changed = after != 0 && watchPosition > after
    if payload["view"] as? String == "paths" {
      return [
        "after": watchPosition, "changed": changed, "watching": true,
        "paths": changed ? watchChangedPaths : [String](),
      ] as [String: Any]
    }
    return [
      "after": watchPosition, "changed": changed, "watching": true,
      "directories": changed ? watchChangedDirectories : [String](),
    ] as [String: Any]
  }

  /// The owner's `ssh.files.index.*` methods in front of a helper that indexes `indexedFiles`.
  private func filesIndex(_ method: String, _ payload: [String: Any]) async throws -> Any {
    XCTAssertEqual(payload["connectionID"] as? String, connection?.connectionID)
    XCTAssertEqual(payload["generation"] as? String, connection?.generation)
    XCTAssertEqual(payload["sessionID"] as? String, Self.helperID)
    let root = try XCTUnwrap(payload["root"] as? String)
    let nvimCWD = toolSnapshot?.registrations.first { $0.address.toolKind == .nvim }?.cwd
    let toolCWDs = toolSnapshot?.registrations.compactMap(\.cwd) ?? []
    XCTAssertTrue(
      root == fileSearchCWD || root == nvimCWD || toolCWDs.contains(root) || root == capturedFileRoot,
      "index root \(root); cwd \(fileSearchCWD), tools \(toolCWDs), "
        + "captured \(String(describing: capturedFileRoot))")
    indexRequests.append(String(method.dropFirst("ssh.files.index.".count)) + ":" + root)
    switch method {
    case "ssh.files.index.open":
      indexNoise = try XCTUnwrap(payload["noise"] as? [String])
      if heldIndexRoot == root { await withCheckedContinuation { pausedFileSearches.append($0) } }
      indexOpens += 1
      return [
        "generation": "index-generation", "cursor": 1, "token": "token-\(indexOpens)", "pages": 1,
        "total": indexedFiles.count, "limited": [String](), "skipped": 0, "depth": 1, "elapsed": 1,
        "watching": indexWatching,
      ] as [String: Any]
    case "ssh.files.index.page":
      XCTAssertEqual(payload["token"] as? String, "token-\(indexOpens)")
      XCTAssertEqual(payload["page"] as? Int, 0)
      XCTAssertNil(payload["noise"], "the owner refuses a list on a page")
      let kept = indexedFiles.filter {
        Set(indexNoise).isDisjoint(with: $0.split(separator: "/").map(String.init))
      }
      return kept.map {
        ["p": $0, "k": indexedKinds[$0] ?? "file", "s": 1, "m": 1.0] as [String: Any]
      }
    case "ssh.files.index.changes":
      XCTAssertEqual(payload["indexGeneration"] as? String, "index-generation")
      // The helper's wait: a change ends it, otherwise it answers empty after a moment. Like the
      // helper, it answers from the caller's cursor, so a reply the caller refused comes again.
      let after = try XCTUnwrap(payload["cursor"] as? NSNumber).uint64Value
      for _ in 0..<10 where indexCursor <= after { try await Task.sleep(for: .milliseconds(5)) }
      return indexChanges.first { ($0["cursor"] as? UInt64 ?? 0) > after }
        ?? [
          "generation": "index-generation", "cursor": indexCursor, "reset": false,
          "upserts": [String](), "removes": [String](), "limited": [String](),
        ] as [String: Any]
    default:
      XCTAssertEqual(method, "ssh.files.index.refresh")
      XCTAssertEqual(payload["indexGeneration"] as? String, "index-generation")
      return [
        "generation": "index-generation", "cursor": 1, "reset": false, "upserts": [String](),
        "removes": [String](), "limited": [String](),
      ] as [String: Any]
    }
  }

  private func files(_ payload: [String: Any]) throws -> Data {
    XCTAssertEqual(payload["connectionID"] as? String, connection?.connectionID)
    XCTAssertEqual(payload["generation"] as? String, connection?.generation)
    XCTAssertEqual(payload["sessionID"] as? String, Self.helperID)
    let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(payload["payload"] as? String)))
    let request = try jsonObject(data)
    let method = try XCTUnwrap(request["method"] as? String)
    let path = try XCTUnwrap(request["path"] as? String)
    fileRequests.append(method + ":" + path)
    let bytes = copyBytes ?? (reportsCWD ? Data("owner preview".utf8) : Data())
    let revision = String(repeating: "a", count: 64)
    let response: [String: Any]
    var kind = RemoteCapabilityMessageKind.response
    let nvimCWD = toolSnapshot?.registrations.first { $0.address.toolKind == .nvim }?.cwd
    if method == SSHRemoteFilesMethod.list.rawValue {
      let name = copyBytes != nil ? "from-book.txt" : reportsCWD ? "notes.txt" : nil
      var entries: [[String: Any]] = name.map { [["name": $0, "kind": "file", "size": bytes.count]] } ?? []
      let folder = path == "/" ? "" : path
      for directory in directories.sorted() where directory.hasPrefix(folder + "/") {
        let name = String(directory.dropFirst(folder.count + 1))
        if !name.contains("/") { entries.append(["name": name, "kind": "directory", "size": 0]) }
      }
      for link in linkTargets.keys.sorted() where link.hasPrefix(folder + "/") {
        let name = String(link.dropFirst(folder.count + 1))
        if !name.contains("/") { entries.append(["name": name, "kind": "symlink", "size": 5]) }
      }
      response = ["entries": entries]
    } else if path == missingFilePath,
      method == SSHRemoteFilesMethod.read.rawValue || method == SSHRemoteFilesMethod.stat.rawValue
    {
      kind = .error
      response = ["code": "not_found"]
    } else if method == SSHRemoteFilesMethod.stat.rawValue, let code = statErrors[path] {
      kind = .error
      response = ["code": code]
    } else if method == SSHRemoteFilesMethod.stat.rawValue {
      response = ["kind": statKinds[path] ?? "file", "size": bytes.count]
    } else if method == SSHRemoteFilesMethod.resolve.rawValue {
      if let code = resolveErrors[path] {
        kind = .error
        response = ["code": code]
      } else if let link = linkTargets[path] {
        response = ["path": link.path, "kind": link.kind]
      } else {
        kind = .error
        response = ["code": "unsupported_method"]
      }
    } else {
      XCTAssertEqual(method, SSHRemoteFilesMethod.read.rawValue)
      if reportsCWD {
        let searchRoot = capturedFileRoot ?? nvimCWD ?? fileSearchCWD
        XCTAssertEqual(request["root"] as? String, searchRoot)
        XCTAssertTrue(path.hasPrefix(searchRoot + "/"))
      } else {
        XCTAssertEqual(path, "/ssh-home/from-book.txt")
      }
      let offset = try XCTUnwrap(request["offset"] as? Int)
      let limit = try XCTUnwrap(request["max_bytes"] as? Int)
      if let expected = request["expected_revision"] as? String { XCTAssertEqual(expected, revision) }
      let end = min(bytes.count, offset + limit)
      if changeDuringCopy && copyBytesServed {
        kind = .error
        response = ["code": "file_changed"]
      } else {
        if limit > 1 { copyBytesServed = true }
        response = [
          "kind": "file", "size": bytes.count, "offset": offset, "encoding": "base64",
          "data": bytes.subdata(in: offset..<end).base64EncodedString(),
          "revision": revision, "hasMore": end < bytes.count,
        ]
      }
    }
    return try JSONEncoder().encode(RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem, requestID: .init(rawValue: "fixture"),
      sequence: 1, messageKind: kind, payload: JSONSerialization.data(withJSONObject: response)))
  }

  private func receipt(_ id: String, _ op: Operation) -> [String: Any] {
    [
      "id": id, "state": op.output == nil ? "staging" : "completed", "received": op.input.count,
      "size": op.output?.count ?? 0, "revision": 1, "pageLimit": 262_144,
    ]
  }
}

private nonisolated(unsafe) var sshServerKey: UInt8 = 0

@MainActor
extension ForwardedWorkspaceGraph {
  /// Stands in for the owner's `ssh.connect_profile`: it makes the pane and starts the owner
  /// fixture's connection before it answers. The graph keeps the server alive.
  @discardableResult
  func standInSSHServer(_ owner: OwnerPaneService) -> PaneCreateServer {
    let server = standInPaneCreateServer()
    mirrorSSHRows(from: owner)
    attachSSHProfile(to: server, owner: owner)
    server.onSSHPaneArrived = { [weak self] pane, tabID in self?.terminalBootstrap.prepare(pane, in: tabID) }
    objc_setAssociatedObject(self, &sshServerKey, server, .OBJC_ASSOCIATION_RETAIN)
    return server
  }
}

@MainActor
extension IbudoRuntime {
  /// The same for the owner Mac's own runtime.
  @discardableResult
  func standInSSHServer(_ owner: OwnerPaneService) -> PaneCreateServer {
    mirrorSSHRows(from: owner)
    attachSSHProfile(to: paneCreateServer, owner: owner)
    paneCreateServer.onSSHPaneArrived = { [weak self] pane, tabID in
      self?.terminalRuntimeBootstrap.prepare(pane, in: tabID)
    }
    return paneCreateServer
  }
}

@MainActor
private func attachSSHProfile(to server: PaneCreateServer, owner: OwnerPaneService) {
  server.sshProfile = try? SSHProfile(
    id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
    address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
  server.onSSHConnect = { pane in try? await owner.connectFromServer(paneID: pane.rawValue) }
  server.onSSHReconnect = { pane, generation in
    try await owner.reconnectFromServer(paneID: pane.rawValue, expectedGeneration: generation)
  }
}
