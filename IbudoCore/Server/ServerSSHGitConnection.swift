import Foundation

/// Git requests remain bound to the connection and its required helper session.
public struct ServerSSHGitConnection: Sendable, Equatable {
  public let resource: ServerSSHConnectionResource
  public let sessionID: String

  public init(resource: ServerSSHConnectionResource, sessionID: String) {
    self.resource = resource
    self.sessionID = sessionID
  }
}
