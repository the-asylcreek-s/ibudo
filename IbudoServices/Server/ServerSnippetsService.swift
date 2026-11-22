import Foundation
import IbudoCore

/// The server's SQLite snapshot owns both panel content and its change cursor.
public actor ServerSnippetsService: ServerSnippetsServing {
  public let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) { self.client = client }

  public func identity() async throws -> ServerIdentity {
    try Task.checkCancellation()
    let handshake = try await client.handshake(expectedServerID: serverID)
    serverID = handshake.cursor.identity.serverID
    return handshake.cursor.identity
  }

  public func listSnippets() async throws -> ServerServiceResult<[Snippet]> {
    let exchange = try await ServerSnippetsExchange(client: client, identity: identity())
    return try await exchange.list()
  }

  public func snippet(id: SnippetID) async throws -> ServerServiceResult<Snippet?> {
    try await readOrMutate("read", request: Request(id: id.rawValue))
  }

  public func create(id: SnippetID, draft: SnippetDraft) async throws
    -> ServerServiceResult<Snippet?>
  {
    let draft = try draft.normalized()
    return try await readOrMutate(
      "create", request: Request(id: id.rawValue, title: draft.title, body: draft.body))
  }

  public func update(id: SnippetID, draft: SnippetDraft) async throws
    -> ServerServiceResult<Snippet?>
  {
    let draft = try draft.normalized()
    return try await readOrMutate(
      "update", request: Request(id: id.rawValue, title: draft.title, body: draft.body))
  }

  public func delete(id: SnippetID) async throws -> ServerServiceResult<Bool> {
    let exchange = try await ServerSnippetsExchange(client: client, identity: identity())
    let reply: ServerServiceResult<Reply> = try await exchange.execute(
      "delete", payload: Request(id: id.rawValue), returning: Reply.self)
    return ServerServiceResult(value: reply.value.deleted, cursor: reply.cursor)
  }

  /// Resolves a submitted operation against its original epoch without replaying it.
  public func mutationResult(operation: ServerSnippetOperation) async throws
    -> ServerServiceResult<ServerSnippetMutationResult>
  {
    let exchange = ServerSnippetsExchange(client: client, identity: operation.identity)
    return try await exchange.recover(operation.id, returning: ServerSnippetMutationResult.self)
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    try await client.waitForChanges(after: cursor)
  }

  private func readOrMutate(_ method: String, request: Request) async throws
    -> ServerServiceResult<Snippet?>
  {
    let exchange = try await ServerSnippetsExchange(client: client, identity: identity())
    let reply: ServerServiceResult<Reply> = try await exchange.execute(
      method, payload: request, returning: Reply.self)
    return ServerServiceResult(value: try reply.value.snippet?.snippet(), cursor: reply.cursor)
  }

  private struct Request: Encodable, Sendable {
    let id: String
    var title: String?
    var body: String?
  }
  private struct Reply: Decodable, Sendable {
    let snippet: ServerSnippetRecord?
    let deleted: Bool
  }
}

/// Wire records retain the existing ISO8601 storage representation.
public struct ServerSnippetMutationResult: Decodable, Sendable {
  private let snippet: ServerSnippetRecord?
  public let deleted: Bool
  public func updatedSnippet() throws -> Snippet? { try snippet?.snippet() }
}

struct ServerSnippetRecord: Decodable, Sendable {
  let id: String
  let title: String
  let body: String
  let createdAt: String
  let updatedAt: String

  func snippet() throws -> Snippet {
    func date(_ value: String) throws -> Date {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = formatter.date(from: value) { return date }
      formatter.formatOptions = [.withInternetDateTime]
      guard let date = formatter.date(from: value) else {
        throw ServerServiceError.invalidResponse
      }
      return date
    }
    return try Snippet(
      id: SnippetID(id), title: title, body: body,
      createdAt: date(createdAt), updatedAt: date(updatedAt))
  }
}
