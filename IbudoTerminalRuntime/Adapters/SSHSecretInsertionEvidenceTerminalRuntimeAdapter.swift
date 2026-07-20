#if DEBUG
  import AppKit
  import CoreGraphics
  import IbudoCore

  @MainActor
  public final class SSHSecretInsertionEvidenceTerminalRuntimeAdapter: TerminalRuntimeAdapter,
    SSHTerminalRuntimeAdapter,
    SSHProcessEvidenceReportingAdapter,
    SSHSecretDeliveringAdapter,
    TerminalFocusRealizingAdapter
  {
    public var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
    public private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
    public private(set) var deliveryCount = 0

    public var deliveryResult: SSHSecretDeliveryResult
    private var generations: [PaneContentID: SSHProcessGeneration] = [:]
    private var states: [PaneContentID: TerminalRuntimeState] = [:]
    private var hosts: [PaneContentID: SSHSecretInsertionEvidenceTerminalView] = [:]

    public init(deliveryResult: SSHSecretDeliveryResult = .delivered) {
      self.deliveryResult = deliveryResult
    }

    public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
      states[request.paneContentID] = .running
      return .running(request.paneContentID)
    }

    public func prepareSSHTerminal(
      _ request: SSHTerminalLaunchRequest
    ) -> TerminalAdapterPrepareResult {
      sshPrepareRequests.append(request)
      generations[request.paneContentID] = request.generation
      states[request.paneContentID] = .running
      sshProcessEvidenceHandler?(
        request.paneContentID,
        request.generation,
        .execSucceeded)
      return .running(request.paneContentID)
    }

    public func hostView(for paneContentID: PaneContentID) -> NSView {
      if let host = hosts[paneContentID] { return host }
      let host = SSHSecretInsertionEvidenceTerminalView()
      host.setAccessibilityIdentifier("ibudo-terminal-evidence-\(paneContentID.rawValue)")
      hosts[paneContentID] = host
      return host
    }

    public func focus(_ paneContentID: PaneContentID) {
      _ = realizeFocus(paneContentID)
    }

    public func realizeFocus(_ paneContentID: PaneContentID) -> Bool {
      guard let host = hosts[paneContentID], let window = host.window else { return false }
      return window.makeFirstResponder(host)
    }

    public func blur(_ paneContentID: PaneContentID) {
      guard let host = hosts[paneContentID], host.window?.firstResponder === host else { return }
      host.window?.makeFirstResponder(nil)
    }

    public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
      hostView(for: paneContentID).setFrameSize(size)
    }

    public func close(
      _ paneContentID: PaneContentID,
      reason: TerminalCloseReason
    ) -> TerminalClosePolicyResult {
      guard states[paneContentID] != nil else { return .notRunning(paneContentID) }
      states[paneContentID] = .closing
      return .closed(paneContentID)
    }

    public func destroy(_ paneContentID: PaneContentID) {
      states[paneContentID] = .destroyed
      generations[paneContentID] = nil
    }

    public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
      states[paneContentID].map {
        TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: $0)
      }
    }

    public func supportsSSHSecretDelivery(
      to paneContentID: PaneContentID,
      expectedGeneration: SSHProcessGeneration
    ) -> Bool {
      states[paneContentID] == .running && generations[paneContentID] == expectedGeneration
    }

    public func deliverSSHSecret(
      _ bytes: Data,
      to paneContentID: PaneContentID,
      expectedGeneration: SSHProcessGeneration
    ) -> SSHSecretDeliveryResult {
      guard !bytes.isEmpty,
        supportsSSHSecretDelivery(
          to: paneContentID,
          expectedGeneration: expectedGeneration)
      else { return .unavailable }
      deliveryCount += 1
      return deliveryResult
    }
  }

  @MainActor
  private final class SSHSecretInsertionEvidenceTerminalView: NSView {
    override var acceptsFirstResponder: Bool { true }
  }
#endif
