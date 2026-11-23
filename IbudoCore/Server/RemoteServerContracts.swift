import Foundation

public enum RemoteServerStatus: String, Decodable, Sendable {
  case connecting
  case connected
  case offline
}

public enum RemoteServerPhase: String, CaseIterable, Sendable {
  case connect
  case findServer
  case checkVersion
}

public struct RemoteServerReason: Decodable, Sendable {
  public let code: String
}

public struct RemoteServerEndpoint: Decodable, Sendable {
  public let socketPath: String
  public let epoch: String
}

public struct RemoteServerRow: Decodable, Identifiable, Sendable {
  public let id: UUID
  public let profileID: UUID
  public let displayName: String
  public let installationID: String
  public let status: RemoteServerStatus
  public let reason: RemoteServerReason?
  public let profileLabel: String?
  public let target: String?
  public let hostname: String?
  public let protocolVersion: Int?
  public let build: String?
  public let endpoint: RemoteServerEndpoint?
}

public struct RemoteServersSnapshot: Decodable, Sendable {
  public struct Local: Decodable, Sendable {
    public let hostname: String
    public let protocolVersion: Int
    public let build: String?
  }

  public let local: Local
  public let servers: [RemoteServerRow]
}
