import IbudoCore

/// A loaded layout and all subsequent operations use one installation and process epoch.
public struct ServerSessionService: Sendable {
  public static let methods = Set(
    ["begin", "append", "submit", "status", "page", "release"].map { "session.exchange.\($0)" })

  private let exchange: ServerExchange

  public var serverID: String { exchange.identity.serverID }

  public init(client: ServerServiceClient, identity: ServerIdentity) {
    exchange = ServerExchange(namespace: "session", client: client, identity: identity)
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
    try await mutate(
      "reset",
      request: Reset(expectedSessionRevision: expectedRevision, resetTerminals: resetTerminals),
      returning: MutationResult.self)
  }

  public func acknowledgeReset(_ resetTerminals: [String]) async throws {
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
