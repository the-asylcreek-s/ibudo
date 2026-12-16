import Foundation
import IbudoCore

/// What the owner reports per pane next to the layout: the shell's cwd and title, and the records
/// programs publish about their work (OSC 7501). `programStatus` always carries every pane that has
/// records, so a pane missing from it has none.
public struct ServerSessionMetadata: Equatable, Sendable {
  public var terminal: [String: ServerSessionService.TerminalMetadata]
  public var programStatus: [String: [ProgramStatusRecord]]

  public init(
    terminal: [String: ServerSessionService.TerminalMetadata] = [:],
    programStatus: [String: [ProgramStatusRecord]] = [:]
  ) {
    self.terminal = terminal
    self.programStatus = programStatus
  }
}

/// A loaded layout and all subsequent operations use one installation and process epoch.
public struct ServerSessionService: Sendable {
  public static let methods = Set(
    ["begin", "append", "submit", "status", "page", "release"].map { "session.exchange.\($0)" })

  private let exchange: ServerExchange
  private let allowsReset: Bool

  public var serverID: String { exchange.identity.serverID }
  public var client: ServerServiceClient { exchange.client }
  public var identity: ServerIdentity { exchange.identity }

  public init(client: ServerServiceClient, identity: ServerIdentity) {
    self.init(client: client, identity: identity, allowsReset: true)
  }

  private init(client: ServerServiceClient, identity: ServerIdentity, allowsReset: Bool) {
    exchange = ServerExchange(namespace: "session", client: client, identity: identity)
    self.allowsReset = allowsReset
  }

  /// Use only with the handshake verified by the forwarded connection.
  public static func loadForwarded(
    client: ServerServiceClient, handshake: ServerHandshake, expectedEpoch: String
  ) async throws -> (service: ServerSessionService, layout: ServerServiceResult<ReadResult>) {
    let identity = handshake.cursor.identity
    guard identity.epoch == expectedEpoch else { throw ServerServiceError.staleIdentity }
    guard handshake.info.hostDefaults == true, methods.isSubset(of: handshake.info.methods),
      handshake.info.sessionLayoutCleanup == true,
      ServerSessionStream.isAvailable(in: handshake.info)
    else { throw ServerServiceError.unsupported }

    let bound = try client.bound(to: identity)
    let service = ServerSessionService(client: bound, identity: identity, allowsReset: false)
    var layout = try await service.read()
    guard layout.value.resetTerminals.isEmpty else { throw ForwardedLayoutError.ownerResetPending }
    if layout.value.snapshot.isEmpty {
      do {
        layout = try await service.bootstrapIfEmpty()
      } catch ServerServiceError.remote("owner_reset_pending", _) {
        throw ForwardedLayoutError.ownerResetPending
      }
      guard layout.value.resetTerminals.isEmpty else { throw ForwardedLayoutError.ownerResetPending }
    }
    return (service, layout)
  }

  public enum ForwardedLayoutError: Error {
    case ownerResetPending
  }

  public static func forwardedUnavailableReason(for error: Error, serverName: String) -> String {
    switch error {
    case ServerServiceError.unsupported, ServerServiceError.remote("unsupported_method", _):
      return "Update Ibudo on \(serverName)."
    case ServerServiceError.staleIdentity:
      return "The connection to \(serverName) changed."
    case ServerServiceError.remote("storage_bootstrap_required", _):
      return "Open Ibudo on \(serverName) to prepare its workspace storage."
    case ForwardedLayoutError.ownerResetPending:
      return "Open Ibudo on \(serverName) to finish resetting its workspace layout."
    default:
      return "Could not read the workspace layout on \(serverName)."
    }
  }

  public func read() async throws -> ServerServiceResult<ReadResult> {
    let result = try await withExchange { exchange in
      try await exchange.execute(
        "read", payload: Read(includeLineage: true),
        mutation: false, returning: ReadResult.self)
    }
    guard result.value.lineage != nil else {
      throw ServerServiceError.invalidResponse
    }
    return result
  }

  public func bootstrapIfEmpty() async throws -> ServerServiceResult<ReadResult> {
    let request = Bootstrap(commandId: UUID().uuidString)
    do {
      let reply = try await client.executeForLocalOwner(
        method: "session.command", payload: request, identity: identity,
        returning: BootstrapReceipt.self)
      guard reply.value.commandId == request.commandId else { throw ServerServiceError.invalidResponse }
    } catch ServerServiceError.timeout {
      let loaded = try await read()
      guard !loaded.value.snapshot.isEmpty else { throw ServerServiceError.timeout }
      return loaded
    }
    let loaded = try await read()
    guard !loaded.value.snapshot.isEmpty else { throw ServerServiceError.invalidResponse }
    return loaded
  }

  public func reset(
    expectedRevision: String, resetTerminals: [String]
  ) async throws -> MutationResult {
    guard allowsReset else { throw ServerServiceError.unsupported }
    return try await mutate(
      "reset",
      request: Reset(expectedSessionRevision: expectedRevision, resetTerminals: resetTerminals),
      returning: MutationResult.self)
  }

  public func acknowledgeReset(_ resetTerminals: [String]) async throws {
    guard allowsReset else { throw ServerServiceError.unsupported }
    _ = try await mutate(
      "acknowledgeReset", request: ResetKeys(resetTerminals: resetTerminals), returning: Empty.self)
  }

  private func mutate<Request: Encodable & Sendable, Result: Decodable & Sendable>(
    _ method: String, request: Request, returning: Result.Type
  ) async throws -> Result {
    try await withExchange { exchange in
      do {
        return try await exchange.execute(
          method, payload: request, mutation: true, returning: returning
        ).value
      } catch let operation as ServerExchange.Unconfirmed {
        do {
          return try await exchange.recover(operation.id, returning: returning).value
        } catch is RejectedOwnerEpoch {
          throw operation
        }
      }
    }
  }

  private func withExchange<Value: Sendable>(
    _ body: (ServerExchange) async throws -> Value
  ) async throws -> Value {
    try await client.withLocalOwnerEpoch(identity) { current in
      try await body(ServerExchange(namespace: "session", client: client, identity: current))
    }
  }

  public struct TerminalMetadata: Decodable, Equatable, Sendable {
    public let cwd: String?
    public let title: String?
    /// Commands finished in the terminal; absent on older servers and until the first one.
    public let commandsFinished: UInt64?

    public init(cwd: String? = nil, title: String? = nil, commandsFinished: UInt64? = nil) {
      self.cwd = cwd
      self.title = title
      self.commandsFinished = commandsFinished
    }

    private enum CodingKeys: String, CodingKey { case cwd, title, commandsFinished }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
      title = try container.decodeIfPresent(String.self, forKey: .title)
      commandsFinished = try? container.decodeIfPresent(UInt64.self, forKey: .commandsFinished)
    }
  }

  public struct ReadResult: Decodable, Sendable {
    public let sessionRevision: String
    /// The stream sequence this snapshot is consistent with. A valid `afterSequence` for the
    /// identity epoch of the read.
    public let sequence: UInt64
    public let snapshot: ServerSessionSnapshot
    public let resetTerminals: [String]
    public let lineage: Lineage?
    public let terminalMetadata: [String: TerminalMetadata]?
    public let programStatus: [String: [ProgramStatusRecord]]?

    public var metadata: ServerSessionMetadata {
      ServerSessionMetadata(terminal: terminalMetadata ?? [:], programStatus: programStatus ?? [:])
    }
  }

  public struct Lineage: Decodable, Equatable, Sendable {
    public let databaseGeneration: String
    public let resetCounter: UInt64
  }

  public struct MutationResult: Decodable, Sendable {
    public struct RemovedTab: Decodable, Sendable {
      public let workspaceID: String
      public let tabID: String
    }

    public let sessionRevision: String
    public let removedTabs: [RemovedTab]
  }

  private struct Empty: Codable, Sendable {}
  private struct Bootstrap: Encodable, Sendable {
    let commandId: String
    let operation = "session.bootstrap"
    let arguments = Empty()
  }
  private struct BootstrapReceipt: Decodable, Sendable {
    let commandId: String
    let sequence: UInt64
  }
  private struct Read: Encodable, Sendable { let includeLineage: Bool? }
  private struct Reset: Encodable, Sendable {
    let expectedSessionRevision: String
    let resetTerminals: [String]
  }
  private struct ResetKeys: Encodable, Sendable {
    let resetTerminals: [String]
  }
}
