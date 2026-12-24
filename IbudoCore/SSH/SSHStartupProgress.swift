import Foundation

public enum SSHStartupStage: Int, Sendable, Equatable, CaseIterable {
  case connecting
  case authenticating
  case connected
  case startingServices
  case helperReady
}

public enum SSHStartupFailure: Sendable, Equatable {
  case connectionFailed
  /// The owning server restarted, which ended a session that had been running.
  case connectionLost
  case connectionEnded
  case remoteServicesDegraded
}

public enum SSHStartupPhase: Sendable, Equatable {
  case running(SSHStartupStage)
  case ready
  case stopped(SSHStartupFailure)
}

public enum SSHConnectionAttention: Sendable, Equatable {
  case connecting
  /// The shell is still connected but the remote helper (files, git, directory tracking) is not.
  case helperDown
  case lost
}

public struct SSHStartupProgress: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public private(set) var capabilityGeneration: SSHCapabilityConnectionGeneration?
  public private(set) var phase: SSHStartupPhase = .running(.connecting)
  public private(set) var completedStages: [SSHStartupStage] = []
  /// The owner's raw connection state.
  public private(set) var managedState: ServerSSHConnectionSnapshot.State?
  public private(set) var canReconnect = false
  public private(set) var serverError: String?
  public private(set) var managedMilestones: [ServerSSHConnectionSnapshot.StartupMilestone] = []

  public init(
    paneContentID: PaneContentID, managed snapshot: ServerSSHConnectionSnapshot
  ) {
    self.paneContentID = paneContentID
    processGeneration = SSHProcessGeneration(managed: snapshot.resource)
    capabilityGeneration = snapshot.helper.flatMap { UUID(uuidString: $0.sessionID) }
      .map { SSHCapabilityConnectionGeneration(id: $0) }
    managedState = snapshot.state
    managedMilestones = snapshot.startupMilestones ?? []
    canReconnect = snapshot.isDown && !snapshot.exitedCleanly
    serverError = snapshot.error
    switch snapshot.state {
    case .accepted, .starting: phase = .running(.connecting)
    case .authenticating: phase = .running(.authenticating)
    case .connected:
      switch snapshot.helper?.state {
      case "ready": phase = .ready
      case nil, "bootstrapping": phase = .running(.startingServices)
      default: phase = .stopped(.remoteServicesDegraded)
      }
    case .failed:
      // The helper only starts once SSH is connected, so this connection dropped later.
      let hadConnected = managedMilestones.contains(.helperStarting)
      phase = .stopped(hadConnected ? .connectionEnded : .connectionFailed)
    case .lost: phase = .stopped(.connectionLost)
    case .disconnecting, .disconnected: phase = .stopped(.connectionEnded)
    }
    completedStages = managedMilestones.dropLast().map(Self.stage(for:))
  }

  private static func stage(for milestone: ServerSSHConnectionSnapshot.StartupMilestone) -> SSHStartupStage {
    switch milestone {
    case .connecting: .connecting
    case .authenticating: .authenticating
    case .helperStarting: .startingServices
    case .helperReady: .helperReady
    case .connected: .connected
    }
  }

  public var isRunning: Bool {
    if case .running = phase { return true }
    return false
  }

  /// The SSH process itself is gone, so Reconnect is the next step rather than a detail.
  public var connectionIsOver: Bool { canReconnect }

  /// What the pane header flags: nothing while the connection is up and healthy.
  public var attention: SSHConnectionAttention? {
    switch phase {
    case .running: .connecting
    case .ready: nil
    case .stopped(.remoteServicesDegraded): .helperDown
    case .stopped: .lost
    }
  }
}
