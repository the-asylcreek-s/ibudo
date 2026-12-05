import IbudoCore

public struct ServerToolOpenService: Sendable {
  public static let methods: Set<String> = ["tools.open.claim", "tools.open.reply"]

  private let client: ServerServiceClient
  private let identity: ServerIdentity

  public init(client: ServerServiceClient, identity: ServerIdentity) {
    self.client = client
    self.identity = identity
  }

  public struct Request: Decodable, Sendable {
    public let id: String
    public let workspaceTabID: String
    public let paneContentID: String
    public let path: String
    public let rootPath: String
    public let sshResource: ServerSSHConnectionResource?
    public let sshSessionID: String?
    /// The 1-based line a clicked terminal link names. Neovim opens have none.
    public let line: Int?

    public init(
      id: String, workspaceTabID: String, paneContentID: String, path: String, rootPath: String,
      sshResource: ServerSSHConnectionResource?, sshSessionID: String?, line: Int? = nil
    ) {
      self.line = line
      self.id = id
      self.workspaceTabID = workspaceTabID
      self.paneContentID = paneContentID
      self.path = path
      self.rootPath = rootPath
      self.sshResource = sshResource
      self.sshSessionID = sshSessionID
    }
  }

  public struct Claim: Decodable, Sendable {
    public let request: Request?
    public let claimToken: String?
    public let expiresInMs: Int64?
  }

  private struct ClaimPayload: Encodable, Sendable {
    let workspaceTabIDs: [String]
  }

  private struct ReplyPayload: Encodable, Sendable {
    let id: String
    let claimToken: String
    let failure: String?
  }

  private struct Receipt: Decodable, Sendable {}

  public func claim(tabID: WorkspaceTabID) async throws -> Claim {
    do {
      // A local owner restart gets a new epoch; keep claiming from the replacement server.
      return try await client.withLocalOwnerEpoch(identity) { owner in
        try await client.execute(
          method: "tools.open.claim", payload: ClaimPayload(workspaceTabIDs: [tabID.rawValue]),
          identity: owner, timeout: 25, returning: Claim.self
        ).value
      }
    } catch is RejectedOwnerEpoch {
      throw ServerServiceError.staleIdentity
    }
  }

  public func reply(id: String, token: String, failure: String?) async throws {
    _ = try await client.withLocalOwnerEpoch(identity) { owner in
      try await client.execute(
        method: "tools.open.reply",
        payload: ReplyPayload(id: id, claimToken: token, failure: failure),
        identity: owner, returning: Receipt.self)
    }
  }
}
