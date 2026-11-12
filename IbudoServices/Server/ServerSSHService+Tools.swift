import Foundation
import IbudoCore

extension ServerSSHService {
  public func tools(_ resource: ServerSSHConnectionResource, sessionID: String) async throws
    -> ServerSSHToolRead
  {
    try await requireOwner(resource)
    return try await client.execute(
      method: "ssh.tools.read", payload: SSHToolRequest(resource, sessionID),
      identity: resource.owner, returning: ServerSSHToolRead.self
    ).value
  }

  public func claimToolComment(
    _ resource: ServerSSHConnectionResource, sessionID: String, id: String, owner: String
  ) async throws -> ServerSSHToolCommentClaim {
    try await requireOwner(resource)
    return try await client.execute(
      method: "ssh.tools.claim", payload: SSHToolRequest(resource, sessionID, id: id, owner: owner),
      identity: resource.owner, returning: ServerSSHToolCommentClaim.self
    ).value
  }

  /// A lost acknowledgment is ambiguous. Never repeat local comment delivery to resolve it.
  public func replyToolComment(
    _ resource: ServerSSHConnectionResource, sessionID: String, id: String, owner: String,
    rejection: String?
  ) async throws {
    struct Reply: Decodable, Sendable {}
    try await requireOwner(resource)
    _ = try await client.execute(
      method: "ssh.tools.reply",
      payload: SSHToolRequest(resource, sessionID, id: id, owner: owner, rejection: rejection),
      identity: resource.owner, returning: Reply.self)
  }

  public func toolAction(
    _ resource: ServerSSHConnectionResource, sessionID: String, payload: Data
  ) async throws -> RemoteCapabilityFrame {
    try await requireOwner(resource)
    return try await SSHProfileExchange(client: client, identity: resource.owner).execute(
      method: "ssh.tools.action", payload: SSHToolRequest(resource, sessionID, payload: payload),
      returning: RemoteCapabilityFrame.self
    ).value
  }
}

private struct SSHToolRequest: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  var id: String?
  var owner: String?
  var rejection: String?
  var payload: Data?

  init(
    _ resource: ServerSSHConnectionResource, _ sessionID: String, id: String? = nil,
    owner: String? = nil, rejection: String? = nil, payload: Data? = nil
  ) {
    connectionID = resource.connectionID
    generation = resource.generation
    self.sessionID = sessionID
    self.id = id
    self.owner = owner
    self.rejection = rejection
    self.payload = payload
  }
}
