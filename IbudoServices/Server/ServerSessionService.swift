import IbudoCore

/// A loaded layout and all subsequent operations use one installation and process epoch.
public struct ServerSessionService: Sendable {
  public static let methods = Set(
    ["begin", "append", "submit", "status", "page", "release"].map { "session.exchange.\($0)" })

  private let exchange: ServerExchange
  private let allowsReset: Bool
  public let supportsLiveLayout: Bool

  public var serverID: String { exchange.identity.serverID }
  public var client: ServerServiceClient { exchange.client }
  public var identity: ServerIdentity { exchange.identity }

  public init(
    client: ServerServiceClient, identity: ServerIdentity, supportsLiveLayout: Bool = false
  ) {
    self.init(
      client: client, identity: identity, allowsReset: true, supportsLiveLayout: supportsLiveLayout)
  }

  private init(
    client: ServerServiceClient, identity: ServerIdentity, allowsReset: Bool, supportsLiveLayout: Bool
  ) {
    exchange = ServerExchange(namespace: "session", client: client, identity: identity)
    self.allowsReset = allowsReset
    self.supportsLiveLayout = supportsLiveLayout
  }

  /// Use only with the handshake verified by the forwarded connection.
  public static func loadForwarded(
    client: ServerServiceClient, handshake: ServerHandshake, expectedEpoch: String
  ) async throws -> (service: ServerSessionService, layout: ServerServiceResult<ReadResult>) {
    let identity = handshake.cursor.identity
    guard identity.epoch == expectedEpoch else { throw ServerServiceError.staleIdentity }
    guard handshake.info.hostDefaults == true, methods.isSubset(of: handshake.info.methods)
    else { throw ServerServiceError.unsupported }

    let bound = try client.bound(to: identity)
    let service = ServerSessionService(
      client: bound, identity: identity, allowsReset: false,
      supportsLiveLayout: handshake.info.sessionLayoutCleanup == true)
    let layout = try await service.read()
    guard layout.value.resetTerminals.isEmpty else { throw ForwardedLayoutError.ownerResetPending }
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

  public func read(
    afterExitActivity: UInt64? = nil, exitActivityEpoch: String? = nil
  ) async throws -> ServerServiceResult<ReadResult> {
    let result = try await withExchange { exchange in
      try await exchange.execute(
        "read", payload: Read(
          includeLineage: supportsLiveLayout ? true : nil,
          afterExitActivity: afterExitActivity.map {
            exitActivityEpoch == nil || exitActivityEpoch == exchange.identity.epoch ? $0 : 0
          }),
        mutation: false, returning: ReadResult.self)
    }
    guard !supportsLiveLayout || result.value.lineage != nil else {
      throw ServerServiceError.invalidResponse
    }
    return result
  }

  public func replace(
    _ snapshot: ServerSessionSnapshot, expectedRevision: String, removedTerminalIDs: [String]? = nil,
    exitActivity: [ActivityEventDraft] = []
  ) async throws -> MutationResult {
    let redactor = ActivityEventRedactor()
    let records = exitActivity.compactMap { draft -> ServerActivityRecord? in
      guard let draft = try? redactor.sanitize(draft),
        let metadata = try? ServerActivityRecord.Metadata(draft.metadata, byteLimit: redactor.limits.metadataJSONBytes)
      else { return nil }
      return ServerActivityRecord(draft: draft, metadata: metadata)
    }
    return try await mutate(
      "replace", request: Replace(
        expectedSessionRevision: expectedRevision, snapshot: snapshot,
        removedTerminalIDs: removedTerminalIDs, exitActivity: records.isEmpty ? nil : records),
      returning: MutationResult.self)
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
  }

  public struct ReadResult: Decodable, Sendable {
    public let sessionRevision: String
    public let snapshot: ServerSessionSnapshot
    public let resetTerminals: [String]
    public let lineage: Lineage?
    public let terminalMetadata: [String: TerminalMetadata]?
    public let exitActivityCursor: UInt64?
    private let exitActivity: [ServerActivityRecord]?

    public var committedExitActivity: [ActivityEventDraft] {
      exitActivity?.compactMap { try? $0.record().draft } ?? []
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
  private struct Read: Encodable, Sendable {
    let includeLineage: Bool?
    let afterExitActivity: UInt64?
  }
  private struct Replace: Encodable, Sendable {
    let expectedSessionRevision: String
    let snapshot: ServerSessionSnapshot
    let removedTerminalIDs: [String]?
    let exitActivity: [ServerActivityRecord]?
  }
  private struct Reset: Encodable, Sendable {
    let expectedSessionRevision: String
    let resetTerminals: [String]
  }
  private struct ResetKeys: Encodable, Sendable {
    let resetTerminals: [String]
  }
}
