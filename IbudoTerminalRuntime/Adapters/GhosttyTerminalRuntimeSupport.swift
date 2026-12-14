import AppKit
import CoreGraphics
import Foundation
import GhosttyTerminal
import IbudoCore

internal struct GhosttyPendingSurfaceResize: Equatable {
  var size: CGSize
  var scale: CGFloat
}

internal enum GhosttySurfaceReadiness: Equatable {
  case waitingForWindow
  case waitingForSize
  case ready
}

internal enum GhosttySurfaceReadinessDecision: Equatable {
  case waitForWindow
  case waitForSize
  case scheduleSurfaceRetry
  case scheduleDeferredResize
  case fail(TerminalRuntimeFailureCode)
}

internal struct GhosttySurfaceReadinessPolicy {
  var maxSurfaceCreationAttempts: Int
  var retryDelay: DispatchTimeInterval
  var deferredResizeDelay: DispatchTimeInterval

  static let production = GhosttySurfaceReadinessPolicy(
    maxSurfaceCreationAttempts: 3,
    retryDelay: .milliseconds(50),
    deferredResizeDelay: .milliseconds(100)
  )
}

internal struct GhosttySurfaceReadinessState: Equatable {
  private let maxSurfaceCreationAttempts: Int
  private(set) var surfaceCreationAttemptCount = 0
  private(set) var pendingResize: GhosttyPendingSurfaceResize?

  init(maxSurfaceCreationAttempts: Int) {
    self.maxSurfaceCreationAttempts = max(1, maxSurfaceCreationAttempts)
  }

  mutating func recordResize(size: CGSize, scale: CGFloat) -> GhosttySurfaceReadinessDecision {
    guard size.width > 0, size.height > 0 else { return .waitForSize }

    pendingResize = GhosttyPendingSurfaceResize(size: size, scale: scale)
    return .scheduleDeferredResize
  }

  mutating func recordSurfaceCreationAttemptFinished(
    readiness: GhosttySurfaceReadiness
  ) -> GhosttySurfaceReadinessDecision {
    switch readiness {
    case .waitingForWindow:
      return .waitForWindow
    case .waitingForSize:
      return .waitForSize
    case .ready:
      surfaceCreationAttemptCount += 1
      guard surfaceCreationAttemptCount >= maxSurfaceCreationAttempts else {
        return .scheduleSurfaceRetry
      }
      return .fail(.terminalSurfaceCreationFailed)
    }
  }

  mutating func recordSurfaceAttached() {
    surfaceCreationAttemptCount = 0
    pendingResize = nil
  }

  mutating func recordSurfaceDetached() {
    surfaceCreationAttemptCount = 0
  }
}

@MainActor
final class GhosttyTerminalHandle {
  let paneContentID: PaneContentID
  let requestedCWD: String?
  let baseEnvironment: [String: String]
  let environment: [String: String]
  var effectiveConfiguration: EffectiveTerminalConfiguration
  let view: TerminalView
  let viewState: TerminalViewState
  var delegate: GhosttyTerminalDelegate?
  var state: TerminalRuntimeState = .pendingSurface
  var stateBeforeClose: TerminalRuntimeState?
  var failureCode: TerminalRuntimeFailureCode?
  var childExitReport: TerminalProcessExitReport?
  var didEmitProcessExit = false
  var surfaceReadiness: GhosttySurfaceReadinessState
  var surfaceCreationRetryWorkItem: DispatchWorkItem?
  var hiddenSurfaceReleaseWorkItem: DispatchWorkItem?
  /// Last visibility the host reported, so repeated reports can be ignored. `nil` after the
  /// adapter changed the view's visibility itself.
  var lastRenderingVisible: Bool?
  /// Frame size when a deferred resize was last scheduled.
  var lastDeferredResizeFrameSize: CGSize?
  var deferredResizeWorkItem: DispatchWorkItem?
  var immediateDeferredResizeWorkItem: DispatchWorkItem?
  var isApplyingDeferredResize = false
  var localServerSession: LocalServerTerminalSession?
  var managedSSHResource: ServerSSHConnectionResource?
  var managedSSHProcessGeneration: SSHProcessGeneration?

  init(
    paneContentID: PaneContentID,
    requestedCWD: String?,
    baseEnvironment: [String: String],
    environment: [String: String],
    effectiveConfiguration: EffectiveTerminalConfiguration,
    view: TerminalView,
    viewState: TerminalViewState,
    surfaceReadiness: GhosttySurfaceReadinessState
  ) {
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.baseEnvironment = baseEnvironment
    self.environment = environment
    self.effectiveConfiguration = effectiveConfiguration
    self.view = view
    self.viewState = viewState
    self.surfaceReadiness = surfaceReadiness
  }

  var isLive: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      true
    case .closing, .destroyed, .failed:
      false
    }
  }

  var acceptsTerminalCloseCallback: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running, .closing:
      true
    case .destroyed, .failed:
      false
    }
  }

  func retire() {
    surfaceCreationRetryWorkItem?.cancel()
    surfaceCreationRetryWorkItem = nil
    hiddenSurfaceReleaseWorkItem?.cancel()
    hiddenSurfaceReleaseWorkItem = nil
    deferredResizeWorkItem?.cancel()
    deferredResizeWorkItem = nil
    immediateDeferredResizeWorkItem?.cancel()
    immediateDeferredResizeWorkItem = nil
    childExitReport = nil
    didEmitProcessExit = true
    localServerSession?.retire()
    localServerSession = nil
    state = .destroyed
    stateBeforeClose = nil
    viewState.onClose = nil
    view.delegate = nil
    view.controller = nil
    view.setSurfaceVisible(false)
    delegate = nil
  }
}
