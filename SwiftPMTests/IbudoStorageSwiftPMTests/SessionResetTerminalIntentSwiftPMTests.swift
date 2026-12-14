import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("Session reset terminal intent")
struct SessionResetTerminalIntentSwiftPMTests {
  private let owner = ServerIdentity(serverID: "owner", epoch: "epoch")

  private func pane(_ id: String, kind: String, payload: String = "{}") -> SessionPaneTabRow {
    SessionPaneTabRow(
      id: id, workspaceTabID: "tab", position: 0, kind: kind, payload: payload,
      updatedAt: Date(timeIntervalSince1970: 0))
  }

  private func resource(operationID: String? = nil) -> ServerSSHConnectionResource {
    let connectionID = UUID().uuidString
    return ServerSSHConnectionResource(
      owner: owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: UUID().uuidString, profileRevision: 1,
      operationID: operationID)
  }

  private func managedPayload(_ resource: ServerSSHConnectionResource) throws -> String {
    let json = String(decoding: try JSONEncoder().encode(resource), as: UTF8.self)
    return "{\"sshTerminalContext\":{\"serverResource\":\(json)}}"
  }

  private func pendingPayload(_ operation: ServerSSHPendingConnection) throws -> String {
    let json = String(decoding: try JSONEncoder().encode(operation), as: UTF8.self)
    return "{\"sshTerminalContext\":{\"pendingServerConnection\":\(json)}}"
  }

  @Test
  func keysCoverLocalTerminalsAndManagedAndPendingSSHPanes() throws {
    let operation = ServerSSHPendingConnection(owner: owner, operationID: UUID().uuidString)
    let managed = resource()
    let rows = [
      pane("local", kind: "terminal"), pane("browser", kind: "browser"),
      pane("managed", kind: "sshTerminal", payload: try managedPayload(managed)),
      pane("pending", kind: "sshTerminal", payload: try pendingPayload(operation)),
      pane("plain-ssh", kind: "sshTerminal"),
    ]
    let intents = try SessionResetTerminalIntent.keys(for: rows).map {
      try SessionResetTerminalIntent(storedKey: $0)
    }
    #expect(intents.count == 3)
    #expect(intents[0].target == .local(terminalID: "local"))
    guard case .managedSSH(let managedIntent) = intents[1].target,
      case .pendingSSH(let pendingIntent) = intents[2].target
    else {
      Issue.record("SSH panes lost their managed or pending identity")
      return
    }
    #expect(managedIntent.paneID == "managed")
    #expect(managedIntent.connectionID == managed.connectionID)
    #expect(managedIntent.generation == managed.generation)
    #expect(pendingIntent.paneID == "pending")
    #expect(pendingIntent.operationID == operation.operationID)
  }

  @Test
  func pendingDropsKeysAdoptedByCurrentPanesAndKeepsTheRest() throws {
    let managed = resource()
    let operation = ServerSSHPendingConnection(owner: owner, operationID: UUID().uuidString)
    let before = [
      pane("local-one", kind: "terminal"), pane("local-two", kind: "terminal"),
      pane("managed", kind: "sshTerminal", payload: try managedPayload(managed)),
      pane("pending", kind: "sshTerminal", payload: try pendingPayload(operation)),
    ]
    let keys = try SessionResetTerminalIntent.keys(for: before)
    #expect(try SessionResetTerminalIntent.pending(in: [], keys: keys).count == 4)

    // A same-ID local pane and a renamed pane holding the same server resource re-adopt theirs.
    let after = [
      pane("local-one", kind: "terminal"),
      pane("renamed", kind: "sshTerminal", payload: try managedPayload(managed)),
    ]
    let remaining = try SessionResetTerminalIntent.pending(in: after, keys: keys)
    #expect(remaining.map(\.target) == [
      .local(terminalID: "local-two"),
      try SessionResetTerminalIntent(storedKey: keys[3]).target,
    ])

    // A resource that carries the pending operation also adopts the pending intent.
    let resolved = [
      pane(
        "managed", kind: "sshTerminal",
        payload: try managedPayload(resource(operationID: operation.operationID)))
    ]
    let afterResolve = try SessionResetTerminalIntent.pending(in: resolved, keys: [keys[3]])
    #expect(afterResolve.isEmpty)
  }

  @Test
  func pendingRejectsUnknownOrMalformedKeys() {
    #expect(throws: (any Error).self) {
      try SessionResetTerminalIntent.pending(in: [], keys: ["\nibudo-reset-v9:{}"])
    }
    #expect(throws: (any Error).self) {
      try SessionResetTerminalIntent.pending(in: [], keys: ["bad\nid"])
    }
  }
}
