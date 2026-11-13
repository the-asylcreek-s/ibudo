import Foundation

public struct ServerSnippetOperation: Sendable, Equatable {
  public let id: String
  public let identity: ServerIdentity

  public init(id: String, identity: ServerIdentity) {
    self.id = id
    self.identity = identity
  }
}

/// Preserve this operation reference when a submitted mutation cannot be confirmed.
public enum ServerSnippetMutationError: Error, Sendable {
  case unconfirmed(ServerSnippetOperation)
}

public protocol ServerSnippetsServing: Sendable {
  func listSnippets() async throws -> ServerServiceResult<[Snippet]>
  func snippet(id: SnippetID) async throws -> ServerServiceResult<Snippet?>
  func create(id: SnippetID, draft: SnippetDraft) async throws -> ServerServiceResult<Snippet?>
  func update(id: SnippetID, draft: SnippetDraft) async throws -> ServerServiceResult<Snippet?>
  func delete(id: SnippetID) async throws -> ServerServiceResult<Bool>
  func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor
}
