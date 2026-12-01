import Foundation
import IbudoCore

public enum SSHStartupDiagnosticPhase: String, CaseIterable, Sendable {
  case connecting
  case startingSSH = "starting_ssh"
  case authenticating
  case connected
  case checkingEnvironment = "checking_environment"
  case installingIntegration = "installing_integration"
  case startingServices = "starting_services"
  case helperReady = "helper_ready"
  case enablingDirectoryTracking = "enabling_directory_tracking"
  case ready
  case directoryTrackingInactive = "directory_tracking_inactive"
  case stopped

  init(_ phase: SSHStartupPhase) {
    switch phase {
    case .running(.connecting): self = .connecting
    case .running(.startingSSH): self = .startingSSH
    case .running(.authenticating): self = .authenticating
    case .running(.connected): self = .connected
    case .running(.checkingEnvironment): self = .checkingEnvironment
    case .running(.installingIntegration): self = .installingIntegration
    case .running(.startingServices): self = .startingServices
    case .running(.helperReady): self = .helperReady
    case .running(.enablingDirectoryTracking): self = .enablingDirectoryTracking
    case .ready: self = .ready
    case .directoryTrackingInactive: self = .directoryTrackingInactive
    case .stopped: self = .stopped
    }
  }
}

public enum SSHStartupDiagnosticReason: String, CaseIterable, Sendable {
  case started
  case startingSSH = "starting_ssh"
  case authenticating
  case connected
  case capabilityRestarted = "capability_restarted"
  case checkingEnvironment = "checking_environment"
  case environmentChecked = "environment_checked"
  case installingIntegration = "installing_integration"
  case integrationInstalled = "integration_installed"
  case toolIntegration = "tool_integration"
  case startingServices = "starting_services"
  case helperReady = "helper_ready"
  case directoryTrackingAccepted = "directory_tracking_accepted"
  case directoryTrackingCleared = "directory_tracking_cleared"
  case activationTimeout = "activation_timeout"
  case connectionFailed = "connection_failed"
  case connectionLost = "connection_lost"
  case connectionEnded = "connection_ended"
  case connectionCancelled = "connection_cancelled"
  case remoteServicesUnavailable = "remote_services_unavailable"
  case remoteServicesDegraded = "remote_services_degraded"
  case remoteServicesEnded = "remote_services_ended"

  init(_ event: SSHStartupEvent) {
    switch event {
    case .startingSSH: self = .startingSSH
    case .authenticating: self = .authenticating
    case .connected: self = .connected
    case .checkingEnvironment: self = .checkingEnvironment
    case .environmentChecked: self = .environmentChecked
    case .installingIntegration: self = .installingIntegration
    case .integrationInstalled: self = .integrationInstalled
    case .toolIntegration: self = .toolIntegration
    case .startingServices: self = .startingServices
    case .helperReady: self = .helperReady
    case .directoryTrackingAccepted: self = .directoryTrackingAccepted
    case .directoryTrackingCleared: self = .directoryTrackingCleared
    case .activationDeadline: self = .activationTimeout
    case .stopped(.connectionFailed): self = .connectionFailed
    case .stopped(.connectionLost): self = .connectionLost
    case .stopped(.connectionEnded): self = .connectionEnded
    case .stopped(.connectionCancelled): self = .connectionCancelled
    case .stopped(.remoteServicesUnavailable): self = .remoteServicesUnavailable
    case .stopped(.remoteServicesDegraded): self = .remoteServicesDegraded
    case .stopped(.remoteServicesEnded): self = .remoteServicesEnded
    }
  }
}

public struct SSHStartupDiagnostic: Equatable, Sendable {
  public static let maximumElapsedMilliseconds = 300_000
  public let phase: SSHStartupDiagnosticPhase
  public let reason: SSHStartupDiagnosticReason
  public let elapsedMilliseconds: Int?

  init(progress: SSHStartupProgress, reason: SSHStartupDiagnosticReason, at now: Date) {
    phase = SSHStartupDiagnosticPhase(progress.phase)
    self.reason = reason
    if progress.isManaged {
      elapsedMilliseconds = nil
    } else {
      let elapsed = now.timeIntervalSince(progress.startedAt) * 1_000
      elapsedMilliseconds = elapsed.isFinite
        ? Int(min(max(elapsed, 0), Double(Self.maximumElapsedMilliseconds))) : 0
    }
  }

  var traceAttributes: [String: String] {
    var attributes = [
      "ssh_startup_phase": phase.rawValue,
      "ssh_startup_reason": reason.rawValue,
    ]
    if let elapsedMilliseconds { attributes["ssh_startup_elapsed_ms"] = String(elapsedMilliseconds) }
    return attributes
  }
}
