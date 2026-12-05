import IbudoCore

/// A composer list and its change cursor belong to one owner and process epoch.
public struct ServerComposerService: Sendable {
  /// Required by forwarded viewers before they sync comments. `composer.update` is left out
  /// so an owner without it still lists, adds and removes; only edits fail there.
  public static let methods: Set<String> = ["composer.list", "composer.add", "composer.remove"]

  private let client: ServerServiceClient
  public let identity: ServerIdentity

  public init(client: ServerServiceClient, identity: ServerIdentity) {
    self.client = client
    self.identity = identity
  }

  public func list(tabID: WorkspaceTabID) async throws -> ServerServiceResult<ListResult> {
    try await execute("composer.list", payload: ListRequest(workspaceTabID: tabID.rawValue))
  }

  public func add(_ comment: ServerComposerComment, tabID: WorkspaceTabID) async throws
    -> ServerServiceResult<MutationResult>
  {
    try await execute(
      "composer.add", payload: AddRequest(workspaceTabID: tabID.rawValue, comment: comment))
  }

  public func remove(ids: [String], tabID: WorkspaceTabID) async throws
    -> ServerServiceResult<MutationResult>
  {
    try await execute(
      "composer.remove", payload: RemoveRequest(workspaceTabID: tabID.rawValue, commentIDs: ids))
  }

  public func update(id: String, commentText: String, tabID: WorkspaceTabID) async throws
    -> ServerServiceResult<MutationResult>
  {
    try await execute(
      "composer.update",
      payload: UpdateRequest(workspaceTabID: tabID.rawValue, commentID: id, commentText: commentText)
    )
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    guard cursor.identity == identity else { throw ServerServiceError.staleIdentity }
    return try await client.waitForChanges(after: cursor, domains: [.composer])
  }

  /// A direct-owner app can relist after its own server process restarts.
  public func reconnectLocalOwner() async throws -> ServerComposerService? {
    try await client.reconnectLocalOwner(after: identity).map {
      ServerComposerService(client: client, identity: $0)
    }
  }

  private func execute<Payload: Encodable & Sendable, Value: Decodable & Sendable>(
    _ method: String, payload: Payload
  ) async throws -> ServerServiceResult<Value> {
    do {
      return try await client.execute(method: method, payload: payload, identity: identity)
    } catch is RejectedOwnerEpoch {
      throw ServerServiceError.staleIdentity
    }
  }

  public struct ListResult: Decodable, Sendable {
    public let comments: [ServerComposerComment]
  }

  public struct MutationResult: Decodable, Sendable {
    public let changed: Bool
  }

  private struct ListRequest: Encodable, Sendable {
    let workspaceTabID: String
  }

  private struct AddRequest: Encodable, Sendable {
    let workspaceTabID: String
    let comment: ServerComposerComment
  }

  private struct RemoveRequest: Encodable, Sendable {
    let workspaceTabID: String
    let commentIDs: [String]
  }

  private struct UpdateRequest: Encodable, Sendable {
    let workspaceTabID: String
    let commentID: String
    let commentText: String
  }
}

/// Inject the service for the workspace owner when wiring composer producers.
public struct SharedComposerComments: Sendable {
  private let service: ServerComposerService

  public init(service: ServerComposerService) {
    self.service = service
  }

  public func add(_ comment: ComposerSourceComment, tabID: WorkspaceTabID) async throws {
    _ = try await service.add(ServerComposerComment(comment), tabID: tabID)
  }

  public func remove(ids: [ComposerSourceCommentID], tabID: WorkspaceTabID) async throws {
    _ = try await service.remove(ids: ids.map(\.rawValue), tabID: tabID)
  }

  public func update(id: ComposerSourceCommentID, commentText: String, tabID: WorkspaceTabID)
    async throws
  {
    _ = try await service.update(id: id.rawValue, commentText: commentText, tabID: tabID)
  }
}
