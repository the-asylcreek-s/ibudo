import Foundation
import IbudoCore

public enum SSHRemoteCapabilityDiagnosticOperation: String, Sendable, CaseIterable {
  case resolveProfileContract = "resolve_profile_contract"
  case waitForAuthentication = "wait_for_authentication"
  case installShellIntegration = "install_shell_integration"
  case installToolIntegrations = "install_tool_integrations"
  case probeHelper = "probe_helper"
  case uploadHelper = "upload_helper"
  case bootstrapHelper = "bootstrap_helper"
  case startPrimaryTransport = "start_primary_transport"
  case startFilesystemTransport = "start_filesystem_transport"
  case startGitTransport = "start_git_transport"
  case cleanupHelper = "cleanup_helper"
  case sessionTransition = "session_transition"
}

public enum SSHRemoteCapabilityDiagnosticResult: String, Sendable, CaseIterable {
  case started
  case succeeded
  case failed
  case cancelled
  case reused
  case degraded
  case ended
}

public struct SSHRemoteCapabilityDiagnosticEvent: Sendable, Equatable {
  public static let maximumDurationMilliseconds = 300_000

  public let operation: SSHRemoteCapabilityDiagnosticOperation
  public let role: SSHCapabilityProcessRole?
  public let state: SSHRemoteCapabilityState
  public let result: SSHRemoteCapabilityDiagnosticResult
  public let diagnostic: SSHRemoteCapabilityDiagnostic?
  public let durationMilliseconds: Int?
  public let protocolCategory: SSHRemoteCapabilityProtocolCategory?
  public let helperVersionCategory: SSHRemoteHelperVersionCategory?
  public let capabilityCount: Int?

  public init(
    operation: SSHRemoteCapabilityDiagnosticOperation,
    role: SSHCapabilityProcessRole?,
    state: SSHRemoteCapabilityState,
    result: SSHRemoteCapabilityDiagnosticResult,
    diagnostic: SSHRemoteCapabilityDiagnostic? = nil,
    durationMilliseconds: Int? = nil,
    protocolCategory: SSHRemoteCapabilityProtocolCategory? = nil,
    helperVersionCategory: SSHRemoteHelperVersionCategory? = nil,
    capabilityCount: Int? = nil
  ) {
    self.operation = operation
    self.role = role
    self.state = state
    self.result = result
    self.diagnostic = diagnostic
    self.durationMilliseconds = durationMilliseconds.map {
      min(max($0, 0), Self.maximumDurationMilliseconds)
    }
    self.protocolCategory = protocolCategory
    self.helperVersionCategory = helperVersionCategory
    self.capabilityCount = capabilityCount.map {
      min(max($0, 0), SSHRemoteHelperCapability.allCases.count)
    }
  }

  static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
    let components = start.duration(to: .now).components
    let seconds = max(components.seconds, 0)
    let milliseconds = seconds.multipliedReportingOverflow(by: 1_000)
    guard !milliseconds.overflow else {
      return maximumDurationMilliseconds
    }
    let attoseconds = max(components.attoseconds, 0) / 1_000_000_000_000_000
    return min(
      Int(milliseconds.partialValue) + Int(attoseconds),
      maximumDurationMilliseconds
    )
  }
}
