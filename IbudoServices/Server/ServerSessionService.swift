import IbudoCore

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
  ) async throws -> (service: ServerSessionService, layout: ReadResult) {
    let identity = handshake.cursor.identity
    guard identity.epoch == expectedEpoch else { throw ServerServiceError.staleIdentity }
    guard handshake.info.hostDefaults == true, methods.isSubset(of: handshake.info.methods)
    else { throw ServerServiceError.unsupported }

    let bound = try client.bound(to: identity)
    let service = ServerSessionService(client: bound, identity: identity, allowsReset: false)
    let layout = try await service.read().value
    guard layout.resetTerminals.isEmpty else { throw ForwardedLayoutError.ownerResetPending }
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
    try await exchange.execute("read", payload: Empty(), mutation: false, returning: ReadResult.self)
  }

  public func replace(
    _ snapshot: ServerSessionSnapshot, expectedRevision: String
  ) async throws -> MutationResult {
    try await mutate(
      "replace", request: Replace(expectedSessionRevision: expectedRevision, snapshot: snapshot),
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
    do {
      return try await exchange.execute(
        method, payload: request, mutation: true, returning: returning
      ).value
    } catch let operation as ServerExchange.Unconfirmed {
      // Query the same receipt. A second submit could commit a different operation.
      return try await exchange.recover(operation.id, returning: returning).value
    }
  }

  public struct ReadResult: Decodable, Sendable {
    public let sessionRevision: String
    public let snapshot: ServerSessionSnapshot
    public let resetTerminals: [String]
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
  private struct Replace: Encodable, Sendable {
    let expectedSessionRevision: String
    let snapshot: ServerSessionSnapshot
  }
  private struct Reset: Encodable, Sendable {
    let expectedSessionRevision: String
    let resetTerminals: [String]
  }
  private struct ResetKeys: Encodable, Sendable {
    let resetTerminals: [String]
  }
}
