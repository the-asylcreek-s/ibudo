import Foundation

/// Exact owner process and connection identity. Restoring this reference never launches SSH.
public struct ServerSSHConnectionResource: Codable, Hashable, Sendable {
  public let owner: ServerIdentity
  public let connectionID: String
  public let generation: String
  public let terminalID: String
  public let profileID: String
  public let profileRevision: UInt64
  public let operationID: String?

  public init(
    owner: ServerIdentity, connectionID: String, generation: String, terminalID: String,
    profileID: String, profileRevision: UInt64, operationID: String? = nil
  ) {
    self.owner = owner
    self.connectionID = connectionID
    self.generation = generation
    self.terminalID = terminalID
    self.profileID = profileID
    self.profileRevision = profileRevision
    self.operationID = operationID
  }
}

public struct ServerSSHConnectionSnapshot: Decodable, Sendable {
  public enum State: String, Codable, Sendable {
    case accepted, starting, authenticating, connected, disconnecting, disconnected, failed, lost

    public var processState: SSHProcessState {
      switch self {
      case .accepted, .starting, .authenticating: .launching
      case .connected: .running
      case .disconnecting: .cancelled
      case .disconnected, .lost: .exited
      case .failed: .launchFailed
      }
    }

    public var isDown: Bool { self == .failed || self == .lost || self == .disconnected }
  }

  public enum StartupMilestone: String, Decodable, Sendable {
    case connecting, authenticating, helperStarting, helperReady, connected
  }

  public let paneID: String?
  public let startupMilestones: [StartupMilestone]?
  public let resource: ServerSSHConnectionResource
  public let state: State
  public let closed: Bool
  public let helper: ServerSSHHelperSnapshot?
  public let error: String?
  public let exitCode: Int?
  public let startedAt: Int64?
  public let endedAt: Int64?

  public var processState: SSHProcessState { state.processState }

  public var exitedCleanly: Bool { state == .disconnected && exitCode == 0 }

  public var isDown: Bool { state.isDown }
}

public struct ServerSSHHelperSnapshot: Decodable, Sendable {
  public struct CWD: Decodable, Sendable {
    public let method: String
    public let configurationGeneration: UInt64
    public let reporterInstanceID: String
    public let reportSequence: UInt64
    public let shell: String
    public let path: String?
    public let invalidCurrent: Bool?
  }

  public let generation: String
  public let sessionID: String
  public let state: String
  public let diagnostic: String?
  public let capabilities: [String]?
  public let cwd: CWD?
  /// The kernel directory of the shell in front, when that shell is not the pane's reporting shell.
  /// Absent from helpers that do not know it.
  public let fallbackCwd: String?
}

/// Persisted before submitting a new connection. Restore only resolves this receipt.
public struct ServerSSHPendingConnection: Codable, Hashable, Sendable {
  public let owner: ServerIdentity
  public let operationID: String

  public init(owner: ServerIdentity, operationID: String) {
    self.owner = owner
    self.operationID = operationID
  }
}
