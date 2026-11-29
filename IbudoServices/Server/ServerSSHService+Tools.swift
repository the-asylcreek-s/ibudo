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
  var payload: Data?

  init(_ resource: ServerSSHConnectionResource, _ sessionID: String, payload: Data? = nil) {
    connectionID = resource.connectionID
    generation = resource.generation
    self.sessionID = sessionID
    self.payload = payload
  }
}
