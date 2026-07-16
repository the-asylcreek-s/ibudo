import AppKit
import CoreGraphics
import IbudoCore

@MainActor
public final class UnavailableTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter,
  SSHProcessEvidenceReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter,
  TerminalRuntimeConfigurationReloadingAdapter
{
  public var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  private var hosts: [PaneContentID: NSTextField] = [:]
  private var failures: [PaneContentID: TerminalRuntimeFailure] = [:]

  public init() {}

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    let failure = TerminalRuntimeFailure(
      code: .terminalRuntimeUnavailable,
      paneContentID: request.paneContentID
    )
    failures[request.paneContentID] = failure
    return .failed(failure)
  }

  public func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    let failure = TerminalRuntimeFailure(
      code: .terminalRuntimeUnavailable,
      paneContentID: request.paneContentID
    )
    failures[request.paneContentID] = failure
    sshProcessEvidenceHandler?(
      request.paneContentID,
      request.generation,
      .launchFailed(.runtimeUnavailable)
    )
    return .failed(failure)
  }

  public func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSTextField(labelWithString: "Terminal runtime unavailable")
    host.setAccessibilityIdentifier("ibudo-terminal-unavailable-\(paneContentID.rawValue)")
    hosts[paneContentID] = host
    return host
  }

  public func focus(_ paneContentID: PaneContentID) {}

  public func blur(_ paneContentID: PaneContentID) {}

  public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  public func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    .failed(
      TerminalConfigReloadFailure(
        paneContentID: paneContentID,
        diagnosticCode: "terminal_config_reload_unsupported",
        message: "Terminal runtime does not support config reload."
      ))
  }

  public func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .notRunning(paneContentID)
  }

  public func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .notRunning(paneContentID)
  }

  public func terminateChild(_ paneContentID: PaneContentID) {}

  public func destroy(_ paneContentID: PaneContentID) {
    hosts[paneContentID] = nil
    failures[paneContentID] = nil
  }

  public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let failure = failures[paneContentID] else {
      return nil
    }

    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: .failed,
      failureCode: failure.code
    )
  }
}
