import Foundation
import IbudoCore

public struct SessionResetTerminalIntent: Sendable, Equatable {
  public enum Target: Sendable, Equatable {
    case local(terminalID: String)
    case managedSSH(ManagedSSH)
    case pendingSSH(PendingSSH)
  }

  public struct ManagedSSH: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let paneID: String
    public let serverID: String
    public let epoch: String
    public let connectionID: String
    public let terminalID: String
    public let generation: String
    public let operationID: String?

    init(paneID: String, resource: ServerSSHConnectionResource) {
      kind = "managedSSH"
      self.paneID = paneID
      serverID = resource.owner.serverID
      epoch = resource.owner.epoch
      connectionID = resource.connectionID
      terminalID = resource.terminalID
      generation = resource.generation
      operationID = resource.operationID
    }

    func ownsSameConnection(as other: Self) -> Bool {
      serverID == other.serverID && epoch == other.epoch && connectionID == other.connectionID
        && terminalID == other.terminalID && generation == other.generation
    }
  }

  public struct PendingSSH: Codable, Sendable, Equatable {
    public let kind: String
    public let paneID: String
    public let serverID: String
    public let epoch: String
    public let operationID: String

    init(paneID: String, operation: ServerSSHPendingConnection) {
      kind = "pendingSSH"
      self.paneID = paneID
      serverID = operation.owner.serverID
      epoch = operation.owner.epoch
      operationID = operation.operationID
    }

    func ownsSameOperation(as other: Self) -> Bool {
      serverID == other.serverID && epoch == other.epoch && operationID == other.operationID
    }
  }

  public let storedKey: String
  public let target: Target
  static let prefix = "\nibudo-reset-v1:"

  init(storedKey: String) throws {
    self.storedKey = storedKey
    if storedKey.hasPrefix(Self.prefix) {
      let data = Data(storedKey.dropFirst(Self.prefix.count).utf8)
      struct Header: Decodable { let kind: String }
      if try JSONDecoder().decode(Header.self, from: data).kind == "pendingSSH" {
        let value = try JSONDecoder().decode(PendingSSH.self, from: data)
        guard !value.paneID.isEmpty, !value.serverID.isEmpty, !value.epoch.isEmpty,
          UUID(uuidString: value.operationID) != nil
        else { throw SessionResetIntentError.invalidIntent }
        target = .pendingSSH(value)
      } else {
        let value = try JSONDecoder().decode(
          ManagedSSH.self, from: Data(storedKey.dropFirst(Self.prefix.count).utf8))
        guard value.kind == "managedSSH", !value.paneID.isEmpty, !value.serverID.isEmpty,
          !value.epoch.isEmpty, UUID(uuidString: value.connectionID) != nil,
          UUID(uuidString: value.generation) != nil,
          value.terminalID == "ssh-\(value.connectionID)"
        else { throw SessionResetIntentError.invalidIntent }
        target = .managedSSH(value)
      }
    } else {
      guard !storedKey.contains("\n"), !storedKey.contains("\r"), !storedKey.contains("\0") else {
        throw SessionResetIntentError.invalidIntent
      }
      target = .local(terminalID: storedKey)
    }
  }

  static func pending(paneID: String, operation: ServerSSHPendingConnection) throws -> Self {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(PendingSSH(paneID: paneID, operation: operation))
    return try Self(storedKey: prefix + String(decoding: data, as: UTF8.self))
  }

  static func managed(paneID: String, resource: ServerSSHConnectionResource) throws -> Self {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(ManagedSSH(paneID: paneID, resource: resource))
    return try Self(storedKey: prefix + String(decoding: data, as: UTF8.self))
  }
}

public enum SessionResetIntentError: Error { case invalidIntent }

extension SessionResetTerminalIntent {
  private struct ManagedPanePayload: Decodable {
    struct Context: Decodable {
      let serverResource: ServerSSHConnectionResource?
      let pendingServerConnection: ServerSSHPendingConnection?
    }
    let sshTerminalContext: Context?
  }

  public static func keys(for paneTabs: [SessionPaneTabRow]) throws -> [String] {
    try paneTabs.filter { $0.kind == "terminal" }.map(\.id)
      + managedResetIntents(in: paneTabs).map(\.storedKey)
  }

  private static func managedResetIntents(
    in paneTabs: [SessionPaneTabRow]
  ) throws -> [SessionResetTerminalIntent] {
    try paneTabs.filter { $0.kind == "sshTerminal" }.compactMap { row in
      let payload = row.payload
      let context = try JSONDecoder().decode(ManagedPanePayload.self, from: Data(payload.utf8))
      if let resource = context.sshTerminalContext?.serverResource {
        return try .managed(paneID: row.id, resource: resource)
      }
      if let pending = context.sshTerminalContext?.pendingServerConnection {
        return try .pending(paneID: row.id, operation: pending)
      }
      return nil
    }
  }

  public static func pending(
    in paneTabs: [SessionPaneTabRow], keys: [String]
  ) throws -> [SessionResetTerminalIntent] {
    let adoptedLocal = Set(paneTabs.filter { $0.kind == "terminal" }.map(\.id))
    let adopted = try managedResetIntents(in: paneTabs)
    let adoptedManaged = adopted.compactMap { intent in
      if case .managedSSH(let value) = intent.target { return value }
      return nil
    }
    return try keys
      .map { try SessionResetTerminalIntent(storedKey: $0) }
      .filter { intent in
        switch intent.target {
        case .local(let id): return !adoptedLocal.contains(id)
        case .pendingSSH(let value):
          let resourceAdopted = adoptedManaged.contains {
            $0.serverID == value.serverID && $0.epoch == value.epoch
              && $0.operationID == value.operationID
          }
          return !resourceAdopted
            && !adopted.contains { candidate in
              if case .pendingSSH(let other) = candidate.target {
                return value.ownsSameOperation(as: other)
              }
              return false
            }
        case .managedSSH(let value):
          return !adoptedManaged.contains { value.ownsSameConnection(as: $0) }
        }
      }
  }
}
