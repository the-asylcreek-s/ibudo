import AppKit
import CoreGraphics
import Foundation
import GhosttyTerminal
import IbudoCore
import OSLog

// DIAG(forwarded-pane-blank): temporary surface lifecycle trace.
let surfaceDiagLogger = Logger(subsystem: "com.ibudo.app", category: "TerminalHost")

/// Long enough that tabs switched between often stay warm; a release costs a snapshot replay on reveal.
private let hiddenSurfaceReleaseDelay: DispatchTimeInterval = .seconds(300)

extension GhosttyTerminalRuntimeAdapter {
  public func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive,
      handle.localServerSession != nil
    else { return }
    surfaceDiagLogger.notice(
      "adapter.visible pane=\(paneContentID.rawValue.prefix(8), privacy: .public) visible=\(visible) released=\(handle.view.isSurfaceReleased) state=\(String(describing: handle.state), privacy: .public) win=\(handle.view.window != nil) hidden=\(handle.view.isHiddenOrHasHiddenAncestor) frame=\(Int(handle.view.frame.width))x\(Int(handle.view.frame.height))")
    handle.view.setSurfaceVisible(visible)
    handle.hiddenSurfaceReleaseWorkItem?.cancel()
    handle.hiddenSurfaceReleaseWorkItem = nil
    if visible {
      guard handle.view.isSurfaceReleased else { return }
      handle.view.restoreSurface()
      (handle.view as? IbudoGhosttyTerminalView)?.retrySurfaceCreationFromAdapter()
      return
    }
    // The local server keeps the screen and scrollback, so a long-hidden surface is freed and
    // rebuilt from the server's snapshot on reveal, like a hidden tab at launch.
    let workItem = DispatchWorkItem { [weak self, weak handle] in
      MainActor.assumeIsolated {
        guard let self, let handle, handle.isLive, self.handles[paneContentID] === handle else { return }
        handle.hiddenSurfaceReleaseWorkItem = nil
        surfaceDiagLogger.notice("adapter.release pane=\(paneContentID.rawValue.prefix(8), privacy: .public)")
        handle.view.releaseSurface()
      }
    }
    handle.hiddenSurfaceReleaseWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + hiddenSurfaceReleaseDelay, execute: workItem)
  }

  public func preservesSessionOnApplicationExit(_ paneContentID: PaneContentID) -> Bool {
    handles[paneContentID]?.localServerSession != nil
  }

  public func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    if handles[paneContentID]?.sshProcessGeneration != nil {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: paneContentID
        )
      )
    }
    let result = preflightClose(paneContentID, reason: reason)
    if case .closed = result {
      terminateChild(paneContentID)
    }
    return result
  }

  public func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard let handle = handles[paneContentID] else {
      return .notRunning(paneContentID)
    }

    guard handle.isLive else {
      return .notRunning(paneContentID)
    }

    let prompt = Self.closeConfirmationPrompt(for: paneContentID)
    let hasLiveSSHSession = handle.sshSession != nil
    let ghosttyNeedsConfirmation =
      handle.state == .running && closeConfirmationPredicate(paneContentID, handle.view)
    let shouldConfirmClose = handle.localServerSession.map { $0.hasStarted && $0.busy }
      ?? (handle.state == .running && (hasLiveSSHSession || ghosttyNeedsConfirmation))

    switch reason {
    case .userRequested where shouldConfirmClose:
      return .requiresConfirmation(prompt)
    case .userConfirmed(let confirmationID)
    where shouldConfirmClose && confirmationID != prompt.id:
      return .requiresConfirmation(prompt)
    case .userRequested, .userConfirmed, .paneDestroyed, .runtimeFailed:
      break
    }

    return .closed(paneContentID)
  }

  public func terminateChild(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      terminateDetachedForwardedTerminal(paneContentID)
      return
    }

    handle.stateBeforeClose = handle.state
    handle.state = .closing
    if let session = handle.localServerSession {
      session.terminate()
    } else {
      terminateDetachedForwardedTerminal(paneContentID)
    }
    handle.closeSSHSessionIfNeeded()
    handle.view.setSurfaceVisible(false)
  }

  private func terminateDetachedForwardedTerminal(_ paneContentID: PaneContentID) {
    guard !serverConnection.isLocal else { return }
    serverConnection.withDetachedTerminalStream { stream in
      stream.send(["op": "terminate", "terminalID": paneContentID.rawValue])
      stream.stop()
    }
  }

  public func cancelClose(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.state == .closing else {
      return
    }

    handle.state = handle.stateBeforeClose ?? .running
    handle.stateBeforeClose = nil
    if handle.isLive {
      handle.view.setSurfaceVisible(true)
    }
  }

  public func destroy(_ paneContentID: PaneContentID) {
    failedHosts[paneContentID] = nil
    guard let handle = handles.removeValue(forKey: paneContentID) else {
      retiredHosts[paneContentID] = retiredHostView(for: paneContentID)
      return
    }

    handle.retire()
    retiredHosts[paneContentID] = retiredHostView(for: paneContentID)
  }

  public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let handle = handles[paneContentID] else {
      return nil
    }

    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: handle.state,
      failureCode: handle.failureCode,
      requestedCWD: handle.requestedCWD,
      environmentKeys: handle.environment.keys.sorted(),
      configFingerprint: handle.effectiveConfiguration.fingerprint,
      configLayerNames: handle.effectiveConfiguration.layerNames,
      configDiagnostics: handle.effectiveConfiguration.diagnostics
    )
  }

  internal func debugRenderedConfiguration(for paneContentID: PaneContentID) -> String? {
    guard let handle = handles[paneContentID] else {
      return nil
    }

    return handle.view.controller?.renderedConfig
  }

  internal func debugPendingSurfaceResize(
    for paneContentID: PaneContentID
  ) -> GhosttyPendingSurfaceResize? {
    handles[paneContentID]?.surfaceReadiness.pendingResize
  }

  func recordSurfaceCreationFailure(
    for paneContentID: PaneContentID,
    code: TerminalRuntimeFailureCode
  ) {
    guard let handle = handles[paneContentID], handle.isLive, handle.state != .running else {
      return
    }
    handle.surfaceCreationRetryWorkItem?.cancel()
    handle.surfaceCreationRetryWorkItem = nil
    handle.deferredResizeWorkItem?.cancel()
    handle.deferredResizeWorkItem = nil
    handle.immediateDeferredResizeWorkItem?.cancel()
    handle.immediateDeferredResizeWorkItem = nil

    handle.state = .failed
    handle.failureCode = code
    failedHosts[paneContentID] = Self.makeFailedHostView(for: paneContentID, code: code)
    if let generation = handle.sshProcessGeneration {
      sshProcessEvidenceHandler?(
        paneContentID, generation, .launchFailed(.surfacePreparationFailed))
    }
    lifecycleHandler?(paneContentID, .failed, code)
  }

  func surfaceCreationAttemptFinished(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    let decision = handle.surfaceReadiness.recordSurfaceCreationAttemptFinished(
      readiness: surfaceReadiness(for: handle)
    )

    switch decision {
    case .waitForWindow, .waitForSize:
      return
    case .scheduleSurfaceRetry:
      scheduleSurfaceCreationRetryIfReady(for: paneContentID)
    case .scheduleDeferredResize:
      scheduleDeferredResize(for: paneContentID)
    case .fail(let code):
      recordSurfaceCreationFailure(for: paneContentID, code: code)
    }
  }

  func scheduleSurfaceCreationRetryIfReady(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID],
      handle.isLive,
      surfaceReadiness(for: handle) == .ready,
      handle.surfaceCreationRetryWorkItem == nil
    else {
      return
    }

    let workItem = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.runScheduledSurfaceCreationRetry(for: paneContentID)
      }
    }
    handle.surfaceCreationRetryWorkItem = workItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + surfaceReadinessPolicy.retryDelay,
      execute: workItem
    )
  }

  func scheduleDeferredResize(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }
    guard !handle.isApplyingDeferredResize else {
      return
    }

    handle.deferredResizeWorkItem?.cancel()

    if handle.immediateDeferredResizeWorkItem == nil {
      let immediateWorkItem = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated {
          guard let handle = self?.handles[paneContentID], handle.isLive else {
            self?.handles[paneContentID]?.immediateDeferredResizeWorkItem = nil
            return
          }
          handle.immediateDeferredResizeWorkItem = nil
          self?.applyDeferredResize(for: paneContentID, clearsScheduledWork: false)
        }
      }

      handle.immediateDeferredResizeWorkItem = immediateWorkItem
      DispatchQueue.main.async(execute: immediateWorkItem)
    }

    let workItem = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        self?.applyDeferredResize(for: paneContentID, clearsScheduledWork: true)
      }
    }
    handle.deferredResizeWorkItem = workItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + surfaceReadinessPolicy.deferredResizeDelay,
      execute: workItem
    )
  }

  internal func runScheduledSurfaceCreationRetry(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    handle.surfaceCreationRetryWorkItem = nil
    guard surfaceReadiness(for: handle) == .ready else {
      return
    }

    (handle.view as? IbudoGhosttyTerminalView)?.retrySurfaceCreationFromAdapter()
  }

  internal func applyDeferredResize(
    for paneContentID: PaneContentID,
    clearsScheduledWork: Bool
  ) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }
    guard !handle.isApplyingDeferredResize else {
      return
    }

    handle.isApplyingDeferredResize = true
    defer {
      handle.isApplyingDeferredResize = false
    }

    if clearsScheduledWork {
      handle.deferredResizeWorkItem = nil
    }
    (handle.view as? IbudoGhosttyTerminalView)?.applyDeferredResizeFromAdapter()
  }

  internal func surfaceReadiness(for handle: GhosttyTerminalHandle) -> GhosttySurfaceReadiness {
    guard handle.state == .pendingSurface else {
      return .waitingForWindow
    }
    guard handle.view.window != nil else {
      return .waitingForWindow
    }
    guard handle.view.bounds.width > 0, handle.view.bounds.height > 0 else {
      return .waitingForSize
    }
    return .ready
  }

  func shouldAttemptSurfaceCreation(for paneContentID: PaneContentID) -> Bool {
    guard let handle = handles[paneContentID], handle.isLive, !handle.view.isSurfaceReleased else {
      return false
    }
    return surfaceReadiness(for: handle) == .ready
  }

  func terminalDidAttachSurface(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }
    guard startSSHSessionIfNeeded(for: handle) else {
      return
    }
    handle.surfaceCreationRetryWorkItem?.cancel()
    handle.surfaceCreationRetryWorkItem = nil
    handle.surfaceReadiness.recordSurfaceAttached()
    handle.localServerSession?.attachSurface()
    surfaceDiagLogger.notice(
      "adapter.attached pane=\(paneContentID.rawValue.prefix(8), privacy: .public) win=\(handle.view.window != nil) hidden=\(handle.view.isHiddenOrHasHiddenAncestor) frame=\(Int(handle.view.frame.width))x\(Int(handle.view.frame.height)) superview=\(String(describing: handle.view.superview.map { type(of: $0) }), privacy: .public)")
    handle.state = .running
    handle.sshOutputBridge?.flushIfSurfaceAvailable()
    scheduleDeferredResize(for: paneContentID)
    lifecycleHandler?(paneContentID, .running, nil)
  }

  func terminalDidDetachSurface(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }
    handle.surfaceReadiness.recordSurfaceDetached()
    surfaceDiagLogger.notice("adapter.detached pane=\(paneContentID.rawValue.prefix(8), privacy: .public)")
    handle.localServerSession?.detachSurface()
    guard handle.sshSession == nil else {
      return
    }
    handle.state = .pendingSurface
    lifecycleHandler?(paneContentID, .pendingSurface, nil)
    scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }

  func terminalDidClose(_ paneContentID: PaneContentID, processAlive: Bool) {
    guard let handle = handles[paneContentID], handle.acceptsTerminalCloseCallback else {
      return
    }

    guard handle.localServerSession == nil else { return }
    handle.state = .closing
    guard !processAlive else {
      return
    }
    if handle.sshSession != nil {
      emitProcessExitAfterCallbackIfNeeded(for: paneContentID)
      return
    }
    emitProcessExitIfNeeded(for: handle)
  }

  func terminalDidReceiveChildExit(
    _ paneContentID: PaneContentID,
    exitCode: Int32,
    runtimeMilliseconds: UInt64
  ) {
    guard let handle = handles[paneContentID], handle.acceptsTerminalCloseCallback else {
      return
    }

    handle.childExitReport = .ghosttyChildExited(
      code: exitCode,
      runtimeMilliseconds: runtimeMilliseconds
    )
  }

  internal func emitProcessExitIfNeeded(for handle: GhosttyTerminalHandle) {
    guard !handle.didEmitProcessExit else {
      return
    }

    handle.didEmitProcessExit = true
    let report = handle.childExitReport ?? .unknown(source: .ghosttyCloseWithoutExitMetadata)
    processExitHandler?(handle.paneContentID, report)
  }

  internal func emitProcessExitAfterCallbackIfNeeded(for paneContentID: PaneContentID) {
    Task { @MainActor [weak self] in
      guard
        let self,
        let handle = handles[paneContentID],
        handle.acceptsTerminalCloseCallback
      else {
        return
      }
      emitProcessExitIfNeeded(for: handle)
    }
  }

  internal func retiredHostView(for paneContentID: PaneContentID) -> NSView {
    if let host = retiredHosts[paneContentID] {
      return host
    }

    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-ghostty-terminal-retired-\(paneContentID.rawValue)")
    retiredHosts[paneContentID] = host
    return host
  }

  internal func failedHostView(
    for paneContentID: PaneContentID,
    code: TerminalRuntimeFailureCode?
  ) -> NSView {
    if let host = failedHosts[paneContentID] {
      return host
    }

    let host = Self.makeFailedHostView(for: paneContentID, code: code)
    failedHosts[paneContentID] = host
    return host
  }

  internal static func makeFailedHostView(
    for paneContentID: PaneContentID,
    code: TerminalRuntimeFailureCode?
  ) -> NSView {
    let label = NSTextField(labelWithString: "Terminal failed to start")
    label.setAccessibilityIdentifier("ibudo-ghostty-terminal-failed-\(paneContentID.rawValue)")
    if let code {
      label.toolTip = code.rawValue
    }
    return label
  }

}
