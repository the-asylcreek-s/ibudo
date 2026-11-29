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
  }

  public struct Claim: Decodable, Sendable {
    public let request: Request?
    public let claimToken: String?
    public let expiresAtUnixMs: Int64?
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
      return try await client.execute(
        method: "tools.open.claim", payload: ClaimPayload(workspaceTabIDs: [tabID.rawValue]),
        identity: identity, timeout: 25, returning: Claim.self
      ).value
    } catch is RejectedOwnerEpoch {
      throw ServerServiceError.staleIdentity
    }
  }

  public func reply(id: String, token: String, failure: String?) async throws {
    _ = try await client.execute(
      method: "tools.open.reply",
      payload: ReplyPayload(id: id, claimToken: token, failure: failure),
      identity: identity, returning: Receipt.self)
  }
}
