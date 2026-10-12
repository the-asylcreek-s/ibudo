import Foundation

/// Safe to display or copy: no paths, labels, identifiers, or provider payloads.
public struct TerminalDiagnosticsReport: Equatable, Sendable {
  public let paneKind: PaneKind
  public let cwdSource: TerminalContextCWDSource
  public let requestedCWDPresent: Bool
  public let reportedCWDPresent: Bool
  public let effectiveCWDPresent: Bool
  public let requestedMatchesReported: Bool?
  public let requestedMatchesEffective: Bool?
  public let reportedMatchesEffective: Bool?
  public let providerStatuses: [TerminalContextProviderStatusSnapshot]
  public let capabilities: [TerminalContextCapability]
  public let unavailableReasons: [TerminalContextUnavailableReason]
  public let connectionGenerationPresent: Bool
  public let helperSessionPresent: Bool
  public let providerGenerationPresent: Bool
  public let toolGenerationPresent: Bool
  public let remoteBridgeStatus: TerminalContextProviderStatus
  public let registeredToolCount: Int
  public let registeredToolKinds: [RemoteToolKind]
  public let selectedToolKind: RemoteToolKind?
  public let sshCapabilityState: SSHRemoteCapabilityState?
  public let sshCapabilityDiagnostic: SSHRemoteCapabilityDiagnostic?
  public let sshCapabilities: [SSHRemoteHelperCapability]

  public init(
    resolved: ResolvedTerminalContextSnapshot,
    sshContext: SSHTerminalPaneContext? = nil,
    now: Date = Date()
  ) {
    let remote = resolved.paneKind == .sshTerminal
    let ssh = remote ? sshContext : nil
    let tools = remote ? resolved.remoteTools : nil
    let requested = remote ? ssh?.requestedRemoteCWD?.path : resolved.requestedCWD.requestedCWD
    let reported = remote ? ssh?.trustedReportedRemoteCWD?.path : resolved.shell.reportedCWD
    let effective = remote ? resolved.remoteCWD?.path : resolved.localCWD
    paneKind = resolved.paneKind
    cwdSource = resolved.cwdSource
    requestedCWDPresent = requested != nil
    reportedCWDPresent = reported != nil
    effectiveCWDPresent = effective != nil
    requestedMatchesReported = Self.matches(requested, reported)
    requestedMatchesEffective = Self.matches(requested, effective)
    reportedMatchesEffective = Self.matches(reported, effective)
    providerStatuses = Array(resolved.providerStatuses.prefix(16))
    capabilities = Array(resolved.capabilities.prefix(16))
    unavailableReasons = Array(resolved.unavailableReasons.prefix(16))
    connectionGenerationPresent = resolved.remoteConnectionGeneration != nil
      || ssh?.remoteConnectionGeneration != nil
      || tools.map { !$0.address.connectionGeneration.isEmpty } == true
    helperSessionPresent = resolved.remoteCapabilitySessionID != nil
      || ssh?.remoteCapabilitySessionID != nil
      || tools.map { !$0.address.remoteCapabilitySessionID.isEmpty } == true
    providerGenerationPresent = resolved.providerGeneration != nil
    sshCapabilityState = ssh?.remoteCapabilityState
    sshCapabilityDiagnostic = ssh?.remoteCapabilityDiagnostic
    sshCapabilities = Array((ssh?.remoteCapabilitySummary?.capabilities ?? []).prefix(16))
    let validOwner = tools?.address.paneContentID == resolved.paneContentID.rawValue
    remoteBridgeStatus = !remote ? .notApplicable : tools == nil ? .unavailable
      : !validOwner ? .invalid : tools!.isFresh(at: now) ? .available : .stale
    registeredToolCount = min(tools?.registrations.count ?? 0, 64)
    registeredToolKinds = [RemoteToolKind.nvim, .tmux].filter { kind in
      tools?.registrations.contains { $0.address.toolKind == kind } == true
    }
    var current = resolved
    current.resolvedAt = now
    let selected = remoteBridgeStatus == .available ? current.selectedRemoteTool : nil
    selectedToolKind = selected?.address.toolKind
    toolGenerationPresent = !(tools?.registrations.isEmpty ?? true)
  }

  private static func matches(_ lhs: String?, _ rhs: String?) -> Bool? {
    guard let lhs, let rhs else { return nil }
    return lhs == rhs
  }
}
