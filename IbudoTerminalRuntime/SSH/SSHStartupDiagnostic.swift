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
}

public struct SSHStartupDiagnostic: Equatable, Sendable {
  public let phase: SSHStartupDiagnosticPhase
  public let reason: SSHStartupDiagnosticReason

  init(progress: SSHStartupProgress, reason: SSHStartupDiagnosticReason) {
    phase = SSHStartupDiagnosticPhase(progress.phase)
    self.reason = reason
  }

  var traceAttributes: [String: String] {
    ["ssh_startup_phase": phase.rawValue, "ssh_startup_reason": reason.rawValue]
  }
}
