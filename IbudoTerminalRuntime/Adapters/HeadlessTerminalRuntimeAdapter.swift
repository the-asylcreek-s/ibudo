import AppKit
import CoreGraphics
import IbudoCore

@MainActor
public final class HeadlessTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter,
  SSHProcessEvidenceReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter,
  TerminalRuntimeConfigurationReloadingAdapter,
  TerminalMetadataReportingAdapter,
  TerminalClipboardPasteDeliveringAdapter,
  TerminalKeyInputDeliveringAdapter
{
  public var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  public var metadataHandler: TerminalMetadataHandler?
  public var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
  public private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  public private(set) var deliveredPasteTexts: [String] = []
  public private(set) var deliveredKeyInputs: [TerminalKeyDeliveryRecord] = []
  private let clipboardTextProvider: @MainActor () -> String?

  private var handles: [PaneContentID: TerminalRuntimeState] = [:]
  private var hosts: [PaneContentID: NSView] = [:]

  public init(
    clipboardTextProvider: @escaping @MainActor () -> String? = {
      NSPasteboard.general.string(forType: .string)
    }
  ) {
    self.clipboardTextProvider = clipboardTextProvider
  }

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles[request.paneContentID] = .pendingSurface
    for signal in metadataSignalsDuringPrepare {
      emitMetadata(request.paneContentID, signal)
    }
    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  public func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    handles[request.paneContentID] = .pendingSurface
    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  public func reportSSHProcessEvidence(
    _ paneContentID: PaneContentID,
    generation: SSHProcessGeneration,
    evidence: SSHProcessEvidence
  ) {
    sshProcessEvidenceHandler?(paneContentID, generation, evidence)
  }

  public func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  public func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-terminal-headless-\(paneContentID.rawValue)")
    hosts[paneContentID] = host
    return host
  }

  public func focus(_ paneContentID: PaneContentID) {}

  public func blur(_ paneContentID: PaneContentID) {}

  public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    hostView(for: paneContentID).setFrameSize(size)
  }

  public func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    guard handles[paneContentID] != nil else {
      return .skipped(paneContentID, reason: "terminal_not_running")
    }

    return .applied(paneContentID, fingerprint: configuration.fingerprint)
  }

  public func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    guard handles[paneContentID] != nil else {
      return false
    }
    guard let text = clipboardTextProvider() else {
      return false
    }
    deliveredPasteTexts.append(text)
    return true
  }

  public func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID) -> TerminalKeyDeliveryResult {
    guard handles[paneContentID] != nil else {
      return .unavailable(
        paneContentID,
        reason: "Terminal pane is unavailable.",
        diagnosticCode: "terminal_key_pane_unavailable"
      )
    }
    return TerminalKeyInputDelivery.deliver(
      key,
      to: paneContentID,
      sendKeyEvent: { event in
        deliveredKeyInputs.append(
          TerminalKeyDeliveryRecord(
            paneContentID: paneContentID,
            key: key,
            input: event
          )
        )
        return true
      }
    )
  }

  public func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard handles[paneContentID] != nil else {
      return .notRunning(paneContentID)
    }

    handles[paneContentID] = .closing
    return .closed(paneContentID)
  }

  public func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles[paneContentID] == nil ? .notRunning(paneContentID) : .closed(paneContentID)
  }

  public func terminateChild(_ paneContentID: PaneContentID) {
    guard handles[paneContentID] != nil else {
      return
    }
    handles[paneContentID] = .closing
  }

  public func destroy(_ paneContentID: PaneContentID) {
    handles[paneContentID] = .destroyed
  }

  public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let state = handles[paneContentID] else {
      return nil
    }

    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: state)
  }
}
