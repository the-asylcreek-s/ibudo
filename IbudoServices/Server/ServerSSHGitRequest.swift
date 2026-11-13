import Foundation
import IbudoCore

struct EmptyGitOperation: Encodable, Sendable {}

struct ServerSSHGitCapabilities: Decodable, Sendable {
  let capabilities: [String]
}

struct ServerSSHGitRequest<Operation: Encodable & Sendable>: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  let operation: Operation

  init(connection: ServerSSHGitConnection, operation: Operation) {
    connectionID = connection.resource.connectionID
    generation = connection.resource.generation
    sessionID = connection.sessionID
    self.operation = operation
  }
}
