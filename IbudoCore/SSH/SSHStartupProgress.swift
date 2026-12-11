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

public enum SSHStartupEvent: Sendable, Equatable {
  case startingSSH
  case authenticating
  case connected
  case checkingEnvironment
  case environmentChecked
  case installingIntegration
  case integrationInstalled
  case toolIntegration(SSHToolIntegrationStatus)
  case startingServices
  case helperReady
  case directoryTrackingAccepted
  case directoryTrackingCleared
  case activationDeadline
  case stopped(SSHStartupFailure)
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

  public mutating func apply(
    _ event: SSHStartupEvent,
    processGeneration: SSHProcessGeneration,
    capabilityGeneration: SSHCapabilityConnectionGeneration?,
    at now: Date = Date()
  ) {
    guard self.processGeneration == processGeneration,
      self.capabilityGeneration == capabilityGeneration
    else { return }
    switch phase {
    case .stopped(.connectionFailed), .stopped(.connectionLost), .stopped(.connectionEnded),
      .stopped(.connectionCancelled):
      return
    default: break
    }
    if case .stopped = phase {
      if case .stopped(let reason) = event,
        reason == .connectionFailed || reason == .connectionLost || reason == .connectionEnded
          || reason == .connectionCancelled
      {
        phase = .stopped(reason)
        settledAt = settledAt ?? now
      }
      return
    }
    switch event {
    case .startingSSH:
      advance(to: .startingSSH)
    case .authenticating:
      advance(to: .authenticating)
    case .connected:
      complete(.connecting)
      advance(to: .connected)
    case .checkingEnvironment:
      advance(to: .checkingEnvironment)
    case .environmentChecked:
      complete(.connecting)
      complete(.checkingEnvironment)
    case .installingIntegration:
      advance(to: .installingIntegration)
    case .integrationInstalled:
      complete(.installingIntegration)
    case .toolIntegration(let status):
      toolIntegrationStatus = status
    case .startingServices:
      advance(to: .startingServices)
    case .helperReady:
      guard helperReadyAt == nil else { return }
      helperReadyAt = now
      complete(.startingServices)
      advance(to: .enablingDirectoryTracking)
    case .directoryTrackingAccepted:
      guard helperReadyAt != nil, phase != .ready else { return }
      if !hasReportedDirectory { settledAt = now }
      hasReportedDirectory = true
      complete(.enablingDirectoryTracking)
      phase = .ready
      settledAt = settledAt ?? now
    case .directoryTrackingCleared:
      guard phase == .ready else { return }
      phase = .directoryTrackingInactive
      settledAt = settledAt ?? now
    case .activationDeadline:
      guard let helperReadyAt, isRunning,
        now.timeIntervalSince(helperReadyAt) >= Self.activationTimeout
      else { return }
      phase = .directoryTrackingInactive
      settledAt = settledAt ?? now
    case .stopped(let reason):
      phase = .stopped(reason)
      settledAt = settledAt ?? now
    }
  }

  private mutating func advance(to stage: SSHStartupStage) {
    guard case .running(let current) = phase, stage.rawValue >= current.rawValue else { return }
    phase = .running(stage)
  }

  private mutating func complete(_ stage: SSHStartupStage) {
    guard !completedStages.contains(stage) else { return }
    completedStages.append(stage)
    completedStages.sort { $0.rawValue < $1.rawValue }
  }
}
