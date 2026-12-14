import Foundation

public enum SSHStartupStage: Int, Sendable, Equatable, CaseIterable {
  case connecting
  case startingSSH
  case authenticating
  case connected
  case checkingEnvironment
  case installingIntegration
  case startingServices
  case enablingDirectoryTracking
  case helperReady
}

public enum SSHStartupFailure: Sendable, Equatable {
  case connectionFailed
  /// The owning server restarted, which ended a session that had been running.
  case connectionLost
  case connectionEnded
  case connectionCancelled
  case remoteServicesUnavailable(SSHRemoteCapabilityDiagnostic?)
  case remoteServicesDegraded(SSHRemoteCapabilityDiagnostic?)
  case remoteServicesEnded
}

public enum SSHStartupPhase: Sendable, Equatable {
  case running(SSHStartupStage)
  case ready
  case directoryTrackingInactive
  case stopped(SSHStartupFailure)
}

public enum SSHConnectionAttention: Sendable, Equatable {
  case connecting
  /// The shell is still connected but the remote helper (files, git, directory tracking) is not.
  case helperDown
  case lost
}

public enum SSHToolIntegrationStatus: Sendable, Equatable {
  case installing
  case installed
  case reused
  case failed
}

public struct SSHStartupProgress: Sendable, Equatable {
  public static let activationTimeout: TimeInterval = 30
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public private(set) var capabilityGeneration: SSHCapabilityConnectionGeneration?
  public let startedAt: Date
  public private(set) var helperReadyAt: Date?
  public private(set) var settledAt: Date?
  public private(set) var phase: SSHStartupPhase = .running(.connecting)
  public private(set) var completedStages: [SSHStartupStage] = []
  public private(set) var hasReportedDirectory = false
  public private(set) var isManaged = false
  /// The owner's raw connection state; only set for managed progress.
  public private(set) var managedState: ServerSSHConnectionSnapshot.State?
  public private(set) var canReconnect = false
  public private(set) var serverError: String?
  public private(set) var managedMilestones: [ServerSSHConnectionSnapshot.StartupMilestone] = []
  public private(set) var toolIntegrationStatus: SSHToolIntegrationStatus?

  public init(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    capabilityGeneration: SSHCapabilityConnectionGeneration? = nil,
    startedAt: Date = Date()
  ) {
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.capabilityGeneration = capabilityGeneration
    self.startedAt = startedAt
  }

  public init(
    paneContentID: PaneContentID, managed snapshot: ServerSSHConnectionSnapshot
  ) {
    self.init(
      paneContentID: paneContentID, processGeneration: SSHProcessGeneration(managed: snapshot.resource),
      capabilityGeneration: snapshot.helper.flatMap { UUID(uuidString: $0.sessionID) }
        .map { SSHCapabilityConnectionGeneration(id: $0) },
      startedAt: .distantPast)
    isManaged = true
    managedState = snapshot.state
    hasReportedDirectory = snapshot.helper?.cwd?.path != nil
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
      default: phase = .stopped(.remoteServicesDegraded(nil))
      }
    case .failed: phase = .stopped(.connectionFailed)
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
  public var connectionIsOver: Bool {
    if isManaged { return canReconnect }
    return switch phase {
    case .stopped(.connectionEnded), .stopped(.connectionFailed), .stopped(.connectionLost),
      .stopped(.connectionCancelled): true
    default: false
    }
  }

  /// What the pane header flags: nothing while the connection is up and healthy.
  public var attention: SSHConnectionAttention? {
    switch phase {
    case .running: .connecting
    case .ready, .directoryTrackingInactive: nil
    case .stopped(.remoteServicesUnavailable), .stopped(.remoteServicesDegraded),
      .stopped(.remoteServicesEnded):
      .helperDown
    case .stopped: .lost
    }
  }

  public func elapsed(at now: Date) -> TimeInterval {
    max(0, (settledAt ?? now).timeIntervalSince(startedAt))
  }

  public mutating func attachCapabilityGeneration(_ generation: SSHCapabilityConnectionGeneration) {
    guard capabilityGeneration != generation else { return }
    if capabilityGeneration != nil {
      let settledAt = hasReportedDirectory ? self.settledAt : nil
      let hasReportedDirectory = self.hasReportedDirectory
      self = SSHStartupProgress(
        paneContentID: paneContentID, processGeneration: processGeneration, startedAt: startedAt)
      // Replacing remote services does not start a new SSH connection.
      self.settledAt = settledAt
      self.hasReportedDirectory = hasReportedDirectory
    }
    capabilityGeneration = generation
  }
}
