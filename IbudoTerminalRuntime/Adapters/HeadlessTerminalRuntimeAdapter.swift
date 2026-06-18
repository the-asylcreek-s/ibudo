import AppKit
import CoreGraphics
import IbudoCore

@MainActor
public final class HeadlessTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalRuntimeConfigurationReloadingAdapter,
  TerminalMetadataReportingAdapter
{
  public var metadataHandler: TerminalMetadataHandler?
  public var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []

  private var handles: [PaneContentID: TerminalRuntimeState] = [:]
  private var hosts: [PaneContentID: NSView] = [:]

  public init() {}

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles[request.paneContentID] = .pendingSurface
    for signal in metadataSignalsDuringPrepare {
      emitMetadata(request.paneContentID, signal)
    }
    return .prepared(request.paneContentID, state: .pendingSurface)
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
