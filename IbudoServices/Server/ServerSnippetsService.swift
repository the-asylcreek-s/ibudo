import Foundation
import IbudoCore

/// The server's SQLite snapshot owns both panel content and its change cursor.
public actor ServerSnippetsService: ServerSnippetsServing {
  public let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) { self.client = client }

  public func identity() async throws -> ServerIdentity {
    try Task.checkCancellation()
    let handshake = try await client.verifiedHandshake(expectedServerID: serverID)
    serverID = handshake.cursor.identity.serverID
    return handshake.cursor.identity
  }

  /// A cached handshake can predate a server restart. A stale read refreshes it and runs once more.
  private func withCurrentIdentity<T>(
    _ operation: (ServerIdentity) async throws -> T
  ) async throws -> T {
    let owner = try await identity()
    do {
      return try await operation(owner)
    } catch ServerServiceError.staleIdentity {
      let refreshed = try await identity()
      guard refreshed != owner else { throw ServerServiceError.staleIdentity }
      return try await operation(refreshed)
    }
  }

  public func listSnippets() async throws -> ServerServiceResult<[Snippet]> {
    struct Empty: Encodable, Sendable {}
    struct ListReply: Decodable, Sendable { let snippets: [ServerSnippetRecord] }
    return try await withCurrentIdentity { owner in
      do {
        let reply = try await client.executeForLocalOwner(
          method: "snippets.list", payload: Empty(), identity: owner, returning: ListReply.self)
        return ServerServiceResult(
          value: try reply.value.snippets.map { try $0.snippet() }, cursor: reply.cursor)
      } catch {
        guard ServerServiceClient.isTooLarge(error) else { throw error }
        // Only a reply beyond one response needs the staged exchange.
        return try await client.withLocalOwnerEpoch(owner) { epoch in
          try await ServerExchange(namespace: "snippets", client: client, identity: epoch)
            .listSnippets()
        }
      }
    }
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
    let reply = try await execute("delete", request: Request(id: id.rawValue))
    return ServerServiceResult(value: reply.value.deleted, cursor: reply.cursor)
  }

  /// Resolves a submitted operation against its original epoch without replaying it.
  public func mutationResult(operation: ServerSnippetOperation) async throws
    -> ServerServiceResult<ServerSnippetMutationResult>
  {
    let exchange = ServerExchange(namespace: "snippets", client: client, identity: operation.identity)
    do {
      return try await exchange.recover(operation.id, returning: ServerSnippetMutationResult.self)
    } catch is ServerExchange.Unconfirmed {
      throw ServerSnippetMutationError.unconfirmed(operation)
    } catch is RejectedOwnerEpoch {
      throw ServerSnippetMutationError.unconfirmed(operation)
    }
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    try await client.waitForChanges(after: cursor, domains: [.snippets])
  }

  private func readOrMutate(_ method: String, request: Request) async throws
    -> ServerServiceResult<Snippet?>
  {
    let reply = try await execute(method, request: request)
    return ServerServiceResult(value: try reply.value.snippet?.snippet(), cursor: reply.cursor)
  }

  private func execute(_ method: String, request: Request) async throws -> ServerServiceResult<Reply> {
    guard method == "read" else { return try await mutate(method, request: request) }
    return try await withCurrentIdentity { owner in
      do {
        return try await client.executeForLocalOwner(
          method: "snippets.read", payload: request, identity: owner, returning: Reply.self)
      } catch {
        guard ServerServiceClient.isTooLarge(error) else { throw error }
        return try await client.withLocalOwnerEpoch(owner) { epoch in
          try await ServerExchange(namespace: "snippets", client: client, identity: epoch).execute(
            method, payload: request, mutation: false, returning: Reply.self)
        }
      }
    }
  }

  /// Never retried: a stale identity after staging must surface rather than replay the write,
  /// so it starts from a fresh handshake.
  private func mutate(_ method: String, request: Request) async throws
    -> ServerServiceResult<Reply>
  {
    try Task.checkCancellation()
    let handshake = try await client.handshake(expectedServerID: serverID)
    serverID = handshake.cursor.identity.serverID
    return try await client.withLocalOwnerEpoch(handshake.cursor.identity) { epoch in
      let exchange = ServerExchange(namespace: "snippets", client: client, identity: epoch)
      do {
        return try await exchange.execute(
          method, payload: request, mutation: true, returning: Reply.self)
      } catch let error as ServerExchange.Unconfirmed {
        throw ServerSnippetMutationError.unconfirmed(.init(id: error.id, identity: epoch))
      }
    }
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
