import Foundation
import IbudoCore

public enum SSHStartupDiagnosticPhase: String, CaseIterable, Sendable {
  case connecting
  case authenticating
  case connected
  case startingServices = "starting_services"
  case helperReady = "helper_ready"
  case ready
  case stopped

  init(_ phase: SSHStartupPhase) {
    switch phase {
    case .running(.connecting): self = .connecting
    case .running(.authenticating): self = .authenticating
    case .running(.connected): self = .connected
    case .running(.startingServices): self = .startingServices
    case .running(.helperReady): self = .helperReady
    case .ready: self = .ready
    case .stopped: self = .stopped
    }
  }
}

public struct SSHStartupDiagnostic: Equatable, Sendable {
  public let phase: SSHStartupDiagnosticPhase

  init(progress: SSHStartupProgress) {
    phase = SSHStartupDiagnosticPhase(progress.phase)
  }

  var traceAttributes: [String: String] {
    ["ssh_startup_phase": phase.rawValue]
  }
}
