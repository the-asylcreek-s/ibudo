import AppKit
import IbudoCore

extension TerminalRuntimeRegistry {
  public func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID) {
    (adapter as? TerminalRenderingVisibilityAdapter)?
      .setRenderingVisible(visible, for: paneContentID)
  }

  public func requestScreen(
    for paneContentID: PaneContentID, deliver: @escaping @MainActor (TerminalScreen) -> Void
  ) {
    (adapter as? TerminalScreenReadingAdapter)?
      .requestScreen(for: paneContentID, deliver: deliver)
  }

  internal func bindAdapterObservedFocusHandler() {
    guard let adapter = adapter as? TerminalObservedFocusReportingAdapter else {
      return
    }

    adapter.observedFocusHandler = { [weak self] paneContentID, focused in
      self?.adapterObservedFocusChanged(paneContentID, focused: focused)
    }
  }

  internal static func firstResponder(_ responder: NSResponder?, represents target: NSView) -> Bool
  {
    guard let responder else {
      return false
    }
    if responder === target {
      return true
    }
    guard let responderView = responder as? NSView else {
      return false
    }
    return responderView.isDescendant(of: target)
  }

  internal func matches(_ window: NSWindow, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else {
      return true
    }
    if intendedWindowID == "main-window" {
      return window === mainWindow
    }
    return intendedWindowID == String(window.windowNumber)
  }

  internal func cancelPendingFocus(for paneContentID: PaneContentID) {
    if pendingFocusIntent?.paneContentID == paneContentID {
      pendingFocusIntent = nil
    }
  }

  internal func bindAdapterMetadataHandler() {
    guard let adapter = adapter as? TerminalMetadataReportingAdapter else {
      return
    }

    adapter.metadataHandler = { [weak self] paneContentID, signal in
      self?.adapterMetadataChanged(paneContentID, signal: signal)
    }
  }

  internal func adapterObservedFocusChanged(_ paneContentID: PaneContentID, focused: Bool) {
    guard !isApplyingProgrammaticFocus else {
      return
    }

    guard focused else {
      if focusedPaneContentID == paneContentID {
        focusedPaneContentID = nil
      }
      return
    }

    guard isLive(paneContentID), popup.paneID != paneContentID, floatingPaneID != paneContentID
    else {
      return
    }

    guard observedFocusEligibility(paneContentID) else {
      return
    }

    guard focusedPaneContentID != paneContentID else {
      return
    }

    focusedPaneContentID = paneContentID
    paneFocusedHandler?(paneContentID)
    observedFocusHandler?(paneContentID)
  }

  internal func adapterMetadataChanged(
    _ paneContentID: PaneContentID,
    signal: TerminalMetadataSignal
  ) {
    guard var entry = entries[paneContentID] else {
      record(
        "terminal.metadata.stale",
        paneContentID: paneContentID,
        state: .destroyed,
        metadataAttributes: ["terminal_metadata_signal": signal.traceName]
      )
      return
    }

    let canDeliverMetadata =
      entry.state == .recorded
      ? signal.isPrepareScoped
      : entry.isLive
    guard canDeliverMetadata else {
      record(
        "terminal.metadata.stale",
        entry: entry,
        metadataAttributes: ["terminal_metadata_signal": signal.traceName]
      )
      return
    }

    if applyRegistryOwnedMetadata(signal, to: &entry.metadataSnapshot) {
      entries[paneContentID] = entry
    }
    metadataHandler?(paneContentID, signal)
  }

  internal func applyRegistryOwnedMetadata(
    _ signal: TerminalMetadataSignal,
    to snapshot: inout TerminalMetadataSnapshot
  ) -> Bool {
    switch signal {
    case .shellIntegrationStatus(let status):
      snapshot.shellIntegrationStatus = status
      return true
    case .workingDirectory, .title, .progress, .desktopNotification, .commandFinished:
      return false
    }
  }

  internal func blurFocusedPaneContent(replacingWith paneContentID: PaneContentID) {
    guard focusedPaneContentID != paneContentID else {
      return
    }
    guard let focusedPaneContentID else {
      return
    }

    blurFocusedPaneContent(focusedPaneContentID)
  }

  internal func blurFocusedPaneContent(_ paneContentID: PaneContentID) {
    focusedPaneContentID = nil
    guard isLive(paneContentID) else {
      return
    }

    adapter.blur(paneContentID)
    record("terminal.lifecycle.blur", paneContentID: paneContentID)
  }

}
