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

enum GhosttyLaunchEnvironment {
  static func sanitized(_ environment: [String: String]) -> [String: String] {
    environment.reduce(into: [String: String]()) { result, pair in
      guard canRenderKey(pair.key), canRenderValue(pair.value) else {
        return
      }
      result[pair.key] = pair.value
    }
  }

  static func terminalConfiguration(for environment: [String: String]) -> TerminalConfiguration {
    let pairs = sanitized(environment).sorted { lhs, rhs in
      lhs.key < rhs.key
    }

    return TerminalConfiguration { builder in
      for pair in pairs {
        builder.withCustom("env", "\(pair.key)=\(pair.value)")
      }
    }
  }

  static func renderedConfiguration(for environment: [String: String]) -> String {
    terminalConfiguration(for: environment).rendered
  }

  private static func canRenderKey(_ key: String) -> Bool {
    !key.isEmpty && !key.contains("=") && !containsConfigTerminator(key)
  }

  private static func canRenderValue(_ value: String) -> Bool {
    !containsConfigTerminator(value)
  }

  private static func containsConfigTerminator(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      scalar.value == 0 || scalar.value == 10 || scalar.value == 13
    }
  }
}

@MainActor
public final class GhosttyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalFocusRealizingAdapter,
  SSHTerminalRuntimeAdapter,
  SSHProcessEvidenceReportingAdapter,
  TerminalProcessExitReportingAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter,
  TerminalCloseCancellationAdapter,
  TerminalObservedFocusReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalMetadataReportingAdapter,
  TerminalRuntimeConfigurationReloadingAdapter,
  TerminalClipboardPasteDeliveringAdapter,
  TerminalKeyInputDeliveringAdapter
{
  public var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  public var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  public var lifecycleHandler:
    (
      @MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void
    )?
  public var observedFocusHandler: TerminalObservedFocusHandler?
  public var workingDirectoryHandler: TerminalWorkingDirectoryHandler?
  public var metadataHandler: TerminalMetadataHandler?
  private let closeConfirmationPredicate: @MainActor (PaneContentID, TerminalView) -> Bool
  private let surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy
  private let shellIntegrationResourcesURL: URL?
  private let shellIntegrationProcessEnvironment: [String: String]
  private let shellIntegrationFileExists: (String) -> Bool
  private let sshSessionFactory: SSHTerminalSessionFactory
  private let configRenderer = TerminalConfigSandwichRenderer()

  private var handles: [PaneContentID: GhosttyTerminalHandle] = [:]
  private var retiredHosts: [PaneContentID: NSView] = [:]
  private var failedHosts: [PaneContentID: NSView] = [:]

  public init(
    shellIntegrationResourcesURL: URL? = Bundle.main.resourceURL,
    shellIntegrationProcessEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    shellIntegrationFileExists: @escaping (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    }
  ) {
    surfaceReadinessPolicy = .production
    closeConfirmationPredicate = Self.ghosttyNeedsCloseConfirmation
    self.shellIntegrationResourcesURL = shellIntegrationResourcesURL
    self.shellIntegrationProcessEnvironment = shellIntegrationProcessEnvironment
    self.shellIntegrationFileExists = shellIntegrationFileExists
    sshSessionFactory = FoundationSSHTerminalSessionFactory()
  }

  init(sshSessionFactory: SSHTerminalSessionFactory) {
    surfaceReadinessPolicy = .production
    closeConfirmationPredicate = Self.ghosttyNeedsCloseConfirmation
    shellIntegrationResourcesURL = Bundle.main.resourceURL
    shellIntegrationProcessEnvironment = ProcessInfo.processInfo.environment
    shellIntegrationFileExists = { FileManager.default.fileExists(atPath: $0) }
    self.sshSessionFactory = sshSessionFactory
  }

  init(
    closeConfirmationPredicate: @MainActor @escaping (PaneContentID, TerminalView) -> Bool,
    sshSessionFactory: SSHTerminalSessionFactory = FoundationSSHTerminalSessionFactory()
  ) {
    surfaceReadinessPolicy = .production
    self.closeConfirmationPredicate = closeConfirmationPredicate
    shellIntegrationResourcesURL = Bundle.main.resourceURL
    shellIntegrationProcessEnvironment = ProcessInfo.processInfo.environment
    shellIntegrationFileExists = { FileManager.default.fileExists(atPath: $0) }
    self.sshSessionFactory = sshSessionFactory
  }

  internal init(
    surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy,
    sshSessionFactory: SSHTerminalSessionFactory = FoundationSSHTerminalSessionFactory()
  ) {
    self.surfaceReadinessPolicy = surfaceReadinessPolicy
    self.closeConfirmationPredicate = Self.ghosttyNeedsCloseConfirmation
    shellIntegrationResourcesURL = Bundle.main.resourceURL
    shellIntegrationProcessEnvironment = ProcessInfo.processInfo.environment
    shellIntegrationFileExists = { FileManager.default.fileExists(atPath: $0) }
    self.sshSessionFactory = sshSessionFactory
  }

  internal init(
    surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy,
    closeConfirmationPredicate: @MainActor @escaping (PaneContentID, TerminalView) -> Bool,
    sshSessionFactory: SSHTerminalSessionFactory = FoundationSSHTerminalSessionFactory()
  ) {
    self.surfaceReadinessPolicy = surfaceReadinessPolicy
    self.closeConfirmationPredicate = closeConfirmationPredicate
    shellIntegrationResourcesURL = Bundle.main.resourceURL
    shellIntegrationProcessEnvironment = ProcessInfo.processInfo.environment
    shellIntegrationFileExists = { FileManager.default.fileExists(atPath: $0) }
    self.sshSessionFactory = sshSessionFactory
  }

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    if let handle = handles[request.paneContentID] {
      return .prepared(request.paneContentID, state: handle.state)
    }

    let shellIntegrationStatus = shellIntegrationStatus(for: request)
    let baseEnvironment = GhosttyLaunchEnvironment.sanitized(request.environment)
    let launchEnvironment =
      shellIntegrationStatus == .injected
      ? GhosttyLaunchEnvironment.sanitized(
        Self.environmentWithGhosttyShellIntegration(
          base: request.environment,
          resourcesURL: shellIntegrationResourcesURL,
          processEnvironment: shellIntegrationProcessEnvironment,
          fileExists: shellIntegrationFileExists
        )
      )
      : baseEnvironment
    let options = TerminalSurfaceOptions(
      backend: .exec,
      workingDirectory: request.requestedCWD,
      context: .split
    )
    let effectiveConfiguration = launchConfiguration(
      request.effectiveConfiguration,
      baseEnvironment: baseEnvironment,
      launchEnvironment: launchEnvironment
    )
    let viewState = TerminalViewState(
      configSource: configSource(for: effectiveConfiguration),
      theme: TerminalTheme()
    )
    let acceptedConfiguration = acceptedInitialConfiguration(
      effectiveConfiguration,
      viewState: viewState
    )
    viewState.configuration = options

    let terminalView = IbudoGhosttyTerminalView(
      frame: .zero,
      paneContentID: request.paneContentID,
      adapter: self
    )
    terminalView.setAccessibilityIdentifier(
      "ibudo-ghostty-terminal-\(request.paneContentID.rawValue)"
    )
    terminalView.configuration = options
    terminalView.controller = viewState.controller

    let handle = GhosttyTerminalHandle(
      paneContentID: request.paneContentID,
      requestedCWD: request.requestedCWD,
      baseEnvironment: baseEnvironment,
      environment: launchEnvironment,
      effectiveConfiguration: acceptedConfiguration,
      view: terminalView,
      viewState: viewState,
      surfaceReadiness: GhosttySurfaceReadinessState(
        maxSurfaceCreationAttempts: surfaceReadinessPolicy.maxSurfaceCreationAttempts
      )
    )
    let delegate = GhosttyTerminalDelegate(adapter: self, handle: handle, viewState: viewState)
    handle.delegate = delegate
    terminalView.delegate = delegate
    handles[request.paneContentID] = handle
    retiredHosts[request.paneContentID] = nil
    failedHosts[request.paneContentID] = nil
    emitMetadata(request.paneContentID, .shellIntegrationStatus(shellIntegrationStatus))

    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  public func prepareSSHTerminal(
    _ request: SSHTerminalLaunchRequest
  ) -> TerminalAdapterPrepareResult {
    if let handle = handles[request.paneContentID] {
      return .prepared(request.paneContentID, state: handle.state)
    }

    let baseEnvironment = GhosttyLaunchEnvironment.sanitized(request.environment)
    let effectiveConfiguration = launchConfiguration(
      request.effectiveConfiguration,
      baseEnvironment: baseEnvironment,
      launchEnvironment: baseEnvironment
    )
    let viewState = TerminalViewState(
      configSource: configSource(for: effectiveConfiguration),
      theme: TerminalTheme()
    )
    let acceptedConfiguration = acceptedInitialConfiguration(
      effectiveConfiguration,
      viewState: viewState
    )
    let sessionBox = HostManagedSSHTerminalSessionBox()
    let terminalSession = InMemoryTerminalSession(
      write: { data in
        sessionBox.write(data)
      },
      resize: { viewport in
        sessionBox.resize(viewport)
      }
    )
    let outputBridge = BoundedSSHTerminalOutputBridge(terminalSession: terminalSession)
    let options = TerminalSurfaceOptions(
      backend: .inMemory(terminalSession),
      workingDirectory: nil,
      context: .split
    )
    viewState.configuration = options

    let terminalView = IbudoGhosttyTerminalView(
      frame: .zero,
      paneContentID: request.paneContentID,
      adapter: self
    )
    terminalView.setAccessibilityIdentifier(
      "ibudo-ghostty-terminal-\(request.paneContentID.rawValue)"
    )
    terminalView.configuration = options
    terminalView.controller = viewState.controller

    let handle = GhosttyTerminalHandle(
      paneContentID: request.paneContentID,
      requestedCWD: nil,
      baseEnvironment: baseEnvironment,
      environment: baseEnvironment,
      effectiveConfiguration: acceptedConfiguration,
      view: terminalView,
      viewState: viewState,
      surfaceReadiness: GhosttySurfaceReadinessState(
        maxSurfaceCreationAttempts: surfaceReadinessPolicy.maxSurfaceCreationAttempts
      ),
      pendingSSHLaunch: GhosttyPendingSSHLaunch(
        request: request,
        terminalSession: terminalSession,
        outputBridge: outputBridge,
        sessionBox: sessionBox
      )
    )
    let delegate = GhosttyTerminalDelegate(adapter: self, handle: handle, viewState: viewState)
    handle.delegate = delegate
    terminalView.delegate = delegate
    handles[request.paneContentID] = handle
    retiredHosts[request.paneContentID] = nil
    failedHosts[request.paneContentID] = nil

    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  public func hostView(for paneContentID: PaneContentID) -> NSView {
    if let handle = handles[paneContentID], handle.state == .failed {
      return failedHostView(for: paneContentID, code: handle.failureCode)
    }
    guard let handle = handles[paneContentID], handle.isLive else {
      return retiredHostView(for: paneContentID)
    }
    return handle.view
  }

  public func focus(_ paneContentID: PaneContentID) {
    _ = realizeFocus(paneContentID)
  }

  func realizeFocus(_ paneContentID: PaneContentID) -> Bool {
    guard let handle = handles[paneContentID], handle.isLive else {
      return false
    }

    guard let window = handle.view.window else {
      return false
    }
    guard window.makeFirstResponder(handle.view) else {
      return false
    }
    return window.firstResponder === handle.view
  }

  public func blur(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID] else {
      return
    }

    if handle.view.window?.firstResponder === handle.view {
      handle.view.window?.makeFirstResponder(nil)
    } else {
      _ = handle.view.resignFirstResponder()
    }
  }

  func terminalObservedFocusChanged(_ paneContentID: PaneContentID, focused: Bool) {
    observedFocusHandler?(paneContentID, focused)
  }

  func terminalDidChangeWorkingDirectory(_ paneContentID: PaneContentID, path: String) {
    workingDirectoryHandler?(paneContentID, path)
    emitMetadata(paneContentID, .workingDirectory(path))
  }

  func terminalDidChangeTitle(_ paneContentID: PaneContentID, title: String) {
    emitMetadata(paneContentID, .title(title))
  }

  func terminalDidReportProgress(
    _ paneContentID: PaneContentID,
    state: TerminalProgressState,
    percent: Int?
  ) {
    emitMetadata(
      paneContentID,
      .progress(TerminalProgressMetadata(state: state.ibudoMetadataState, percent: percent))
    )
  }

  func terminalDidRequestDesktopNotification(
    _ paneContentID: PaneContentID,
    title: String,
    body: String
  ) {
    emitMetadata(
      paneContentID,
      .desktopNotification(TerminalDesktopNotificationReport(title: title, body: body))
    )
  }

  func terminalDidFinishCommand(
    _ paneContentID: PaneContentID,
    exitCode: Int?,
    durationNanos: UInt64
  ) {
    emitMetadata(
      paneContentID,
      .commandFinished(
        TerminalCommandFinishedReport(exitCode: exitCode, durationNanos: durationNanos)
      )
    )
  }

  public func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    _ = handle.surfaceReadiness.recordResize(size: size, scale: scale)
    handle.view.setFrameSize(size)
    handle.view.fitToSize()
    scheduleDeferredResize(for: paneContentID)
    scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }

  public func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    guard let handle = handles[paneContentID], handle.isLive else {
      return .skipped(paneContentID, reason: "terminal_not_running")
    }
    let reloadConfiguration = configurationWithAdapterEnvironment(configuration, handle: handle)
    guard handle.effectiveConfiguration.fingerprint != reloadConfiguration.fingerprint else {
      return .unchanged(paneContentID, fingerprint: reloadConfiguration.fingerprint)
    }

    let didApply = handle.viewState.controller.updateConfigSource(configSource(for: reloadConfiguration))
    guard didApply else {
      return .failed(
        TerminalConfigReloadFailure(
          paneContentID: paneContentID,
          diagnosticCode: rejectionDiagnosticCode(for: reloadConfiguration),
          message: "Terminal runtime rejected generated configuration."
        ))
    }

    handle.effectiveConfiguration = reloadConfiguration
    return .applied(paneContentID, fingerprint: reloadConfiguration.fingerprint)
  }

  public func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    guard let handle = handles[paneContentID], handle.state == .running else {
      return false
    }

    return Self.deliverClipboardPaste(
      to: paneContentID,
      invokeBinding: handle.view.performBindingAction
    )
  }

  static func deliverClipboardPaste(
    to _: PaneContentID,
    invokeBinding: (String) -> Bool
  ) -> Bool {
    invokeBinding("paste_from_clipboard")
  }

  public func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID) -> TerminalKeyDeliveryResult {
    guard let handle = handles[paneContentID] else {
      return .unavailable(
        paneContentID,
        reason: "Terminal pane is unavailable.",
        diagnosticCode: "terminal_key_pane_unavailable"
      )
    }
    guard handle.state == .running else {
      return .unavailable(
        paneContentID,
        reason: "Terminal is not running.",
        diagnosticCode: "terminal_key_not_running"
      )
    }
    return TerminalKeyInputDelivery.deliver(
      key,
      to: paneContentID,
      sendKeyEvent: { event in
        handle.view.sendHardwareKey(
          keyCode: event.keyCode,
          modifiers: event.modifiers.ghosttyModifiers,
          text: event.text,
          unshiftedCodepoint: event.unshiftedCodepoint
        )
      }
    )
  }

  private func launchConfiguration(
    _ configuration: EffectiveTerminalConfiguration?,
    baseEnvironment: [String: String],
    launchEnvironment: [String: String]
  ) -> EffectiveTerminalConfiguration {
    guard let configuration else {
      return EffectiveTerminalConfiguration(
        contents: GhosttyLaunchEnvironment.terminalConfiguration(for: launchEnvironment).rendered,
        fingerprint: "environment-only",
        layerNames: ["runtime_overrides"]
      )
    }

    return configRenderer.appendingRuntimeEnvironment(
      adapterRuntimeEnvironment(baseEnvironment: baseEnvironment, launchEnvironment: launchEnvironment),
      to: configuration,
      layerName: "runtime_shell_integration"
    )
  }

  private func shellIntegrationStatus(
    for request: LocalTerminalLaunchRequest
  ) -> TerminalShellIntegrationStatus {
    if let configuredStatus = request.effectiveConfiguration.flatMap({
      TerminalShellIntegrationConfigScanner.explicitStatus(in: $0)
    }), configuredStatus == .disabled {
      return .disabled
    }

    let launchEnvironment = Self.environmentWithGhosttyShellIntegration(
      base: request.environment,
      resourcesURL: shellIntegrationResourcesURL,
      processEnvironment: shellIntegrationProcessEnvironment,
      fileExists: shellIntegrationFileExists
    )
    return launchEnvironment == request.environment ? .unavailable : .injected
  }

  private func configurationWithAdapterEnvironment(
    _ configuration: EffectiveTerminalConfiguration,
    handle: GhosttyTerminalHandle
  ) -> EffectiveTerminalConfiguration {
    configRenderer.appendingRuntimeEnvironment(
      adapterRuntimeEnvironment(
        baseEnvironment: handle.baseEnvironment,
        launchEnvironment: handle.environment
      ),
      to: configuration,
      layerName: "runtime_shell_integration"
    )
  }

  private func configSource(
    for configuration: EffectiveTerminalConfiguration
  ) -> TerminalController.ConfigSource {
    guard configuration.usesRecursiveConfigSandwich else {
      return .generated(configuration.contents)
    }
    return .generatedSandwich(
      preRecursive: configuration.preRecursiveContents,
      postRecursive: configuration.postRecursiveContents
    )
  }

  private func adapterRuntimeEnvironment(
    baseEnvironment: [String: String],
    launchEnvironment: [String: String]
  ) -> [String: String] {
    launchEnvironment.filter { key, value in
      baseEnvironment[key] != value
    }
  }

  private func acceptedInitialConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    viewState: TerminalViewState
  ) -> EffectiveTerminalConfiguration {
    let expectedContents = configuration.contents.trimmingCharacters(in: .whitespacesAndNewlines)
    guard viewState.renderedConfig.contains(expectedContents) else {
      return configRenderer.replacingContents(
        viewState.renderedConfig,
        of: configuration,
        layerName: "runtime_fallback",
        diagnostics: [
          TerminalConfigDiagnostic(
            diagnosticCode: rejectionDiagnosticCode(for: configuration),
            message: "Terminal runtime rejected generated configuration during launch."
          )
        ]
      )
    }

    return configuration
  }

  private func rejectionDiagnosticCode(
    for configuration: EffectiveTerminalConfiguration
  ) -> String {
    configuration.layerNames.contains("imported_ghostty")
      ? "terminal_config_import_invalid"
      : "terminal_config_runtime_rejected"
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
    let shouldConfirmClose =
      handle.state == .running
      && (hasLiveSSHSession || ghosttyNeedsConfirmation)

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
      return
    }

    handle.stateBeforeClose = handle.state
    handle.state = .closing
    handle.closeSSHSessionIfNeeded()
    handle.view.setSurfaceVisible(false)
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

  private func sshSessionExited(
    _ paneContentID: PaneContentID,
    generation: SSHProcessGeneration,
    report: TerminalProcessExitReport
  ) {
    sshProcessEvidenceHandler?(
      paneContentID,
      generation,
      .exited(status: report.status, runtimeDurationNanos: report.runtimeDurationNanos)
    )
    guard let handle = handles[paneContentID],
      handle.sshProcessGeneration == generation,
      handle.acceptsTerminalCloseCallback
    else {
      return
    }

    handle.clearSSHSessionAfterExit()
    handle.childExitReport = report
    emitProcessExitIfNeeded(for: handle)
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
      sshProcessEvidenceHandler?(paneContentID, generation, .launchFailed(.surfacePreparationFailed))
    }
    lifecycleHandler?(paneContentID, .failed, code)
  }

  fileprivate func surfaceCreationAttemptFinished(for paneContentID: PaneContentID) {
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

  fileprivate func scheduleSurfaceCreationRetryIfReady(for paneContentID: PaneContentID) {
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

  fileprivate func scheduleDeferredResize(for paneContentID: PaneContentID) {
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

  private func runScheduledSurfaceCreationRetry(for paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }

    handle.surfaceCreationRetryWorkItem = nil
    guard surfaceReadiness(for: handle) == .ready else {
      return
    }

    (handle.view as? IbudoGhosttyTerminalView)?.retrySurfaceCreationFromAdapter()
  }

  private func applyDeferredResize(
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

  private func surfaceReadiness(for handle: GhosttyTerminalHandle) -> GhosttySurfaceReadiness {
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

  fileprivate func shouldAttemptSurfaceCreation(for paneContentID: PaneContentID) -> Bool {
    guard let handle = handles[paneContentID], handle.isLive else {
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
    handle.state = .running
    handle.sshOutputBridge?.flushIfSurfaceAvailable()
    scheduleDeferredResize(for: paneContentID)
    lifecycleHandler?(paneContentID, .running, nil)
  }

  private func startSSHSessionIfNeeded(for handle: GhosttyTerminalHandle) -> Bool {
    guard let pendingSSHLaunch = handle.pendingSSHLaunch else {
      return true
    }

    let generation = pendingSSHLaunch.request.generation

    do {
      let sshSession = try sshSessionFactory.startSession(
        for: pendingSSHLaunch.request,
        terminalSession: pendingSSHLaunch.terminalSession,
        outputBridge: pendingSSHLaunch.outputBridge,
        onExec: { [weak self] in
          self?.sshProcessEvidenceHandler?(handle.paneContentID, generation, .execSucceeded)
        },
        onExit: { [weak self] report in
          self?.sshSessionExited(handle.paneContentID, generation: generation, report: report)
        }
      )
      pendingSSHLaunch.sessionBox.setSession(sshSession)
      handle.sshSession = sshSession
      handle.sshSessionBox = pendingSSHLaunch.sessionBox
      handle.pendingSSHLaunch = nil
      return true
    } catch {
      handle.pendingSSHLaunch = nil
      let code = (error as? SSHSessionLaunchError)?.code ?? .factorySetupFailed
      failSSHLaunch(handle, code: code)
      return false
    }
  }

  private func failSSHLaunch(
    _ handle: GhosttyTerminalHandle,
    code: SSHProcessLaunchFailureCode
  ) {
    handle.state = .failed
    handle.failureCode = .terminalRuntimeUnavailable
    failedHosts[handle.paneContentID] = Self.makeFailedHostView(
      for: handle.paneContentID,
      code: .terminalRuntimeUnavailable
    )
    if let generation = handle.sshProcessGeneration {
      sshProcessEvidenceHandler?(handle.paneContentID, generation, .launchFailed(code))
    }
    lifecycleHandler?(handle.paneContentID, .failed, .terminalRuntimeUnavailable)
  }

  func terminalDidDetachSurface(_ paneContentID: PaneContentID) {
    guard let handle = handles[paneContentID], handle.isLive else {
      return
    }
    handle.surfaceReadiness.recordSurfaceDetached()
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

  private func emitProcessExitIfNeeded(for handle: GhosttyTerminalHandle) {
    guard !handle.didEmitProcessExit else {
      return
    }

    handle.didEmitProcessExit = true
    let report = handle.childExitReport ?? .unknown(source: .ghosttyCloseWithoutExitMetadata)
    processExitHandler?(handle.paneContentID, report)
  }

  private func emitProcessExitAfterCallbackIfNeeded(for paneContentID: PaneContentID) {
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

  private func retiredHostView(for paneContentID: PaneContentID) -> NSView {
    if let host = retiredHosts[paneContentID] {
      return host
    }

    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-ghostty-terminal-retired-\(paneContentID.rawValue)")
    retiredHosts[paneContentID] = host
    return host
  }

  private func failedHostView(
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

  private static func makeFailedHostView(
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

  private static func ghosttyNeedsCloseConfirmation(
    paneContentID _: PaneContentID,
    view: TerminalView
  ) -> Bool {
    view.needsConfirmQuit
  }

  static func environmentWithGhosttyShellIntegration(
    base: [String: String],
    resourcesURL: URL? = Bundle.main.resourceURL,
    processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> [String: String] {
    guard let resourcesURL else {
      return base
    }

    let zshDirectory =
      resourcesURL
      .appendingPathComponent("shell-integration", isDirectory: true)
      .appendingPathComponent("zsh", isDirectory: true)
    let bootstrapPath = zshDirectory.appendingPathComponent(".zshenv").path
    guard fileExists(bootstrapPath) else {
      return base
    }

    let shellPath = base["SHELL"] ?? processEnvironment["SHELL"] ?? "/bin/zsh"
    guard URL(fileURLWithPath: shellPath).lastPathComponent == "zsh" else {
      return base
    }

    var environment = base
    environment["GHOSTTY_RESOURCES_DIR"] = resourcesURL.path
    let originalZdotdir = base["ZDOTDIR"] ?? processEnvironment["ZDOTDIR"]
    if let originalZdotdir, !originalZdotdir.isEmpty, originalZdotdir != zshDirectory.path {
      environment["GHOSTTY_ZSH_ZDOTDIR"] = originalZdotdir
    }
    environment["ZDOTDIR"] = zshDirectory.path
    return environment
  }

  private static func closeConfirmationPrompt(
    for paneContentID: PaneContentID
  ) -> ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: "terminal-close-\(paneContentID.rawValue)",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
  }
}

@MainActor
private final class GhosttyTerminalHandle {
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
  var deferredResizeWorkItem: DispatchWorkItem?
  var immediateDeferredResizeWorkItem: DispatchWorkItem?
  var isApplyingDeferredResize = false
  var pendingSSHLaunch: GhosttyPendingSSHLaunch?
  var sshSession: HostManagedSSHTerminalSession?
  var sshSessionBox: HostManagedSSHTerminalSessionBox?
  var sshOutputBridge: SSHTerminalOutputReceiving?
  let sshProcessGeneration: SSHProcessGeneration?

  init(
    paneContentID: PaneContentID,
    requestedCWD: String?,
    baseEnvironment: [String: String],
    environment: [String: String],
    effectiveConfiguration: EffectiveTerminalConfiguration,
    view: TerminalView,
    viewState: TerminalViewState,
    surfaceReadiness: GhosttySurfaceReadinessState,
    sshSession: HostManagedSSHTerminalSession? = nil,
    pendingSSHLaunch: GhosttyPendingSSHLaunch? = nil
  ) {
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.baseEnvironment = baseEnvironment
    self.environment = environment
    self.effectiveConfiguration = effectiveConfiguration
    self.view = view
    self.viewState = viewState
    self.surfaceReadiness = surfaceReadiness
    self.sshSession = sshSession
    self.pendingSSHLaunch = pendingSSHLaunch
    sshProcessGeneration = pendingSSHLaunch?.request.generation
    sshSessionBox = pendingSSHLaunch?.sessionBox
    sshOutputBridge = pendingSSHLaunch?.outputBridge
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
    deferredResizeWorkItem?.cancel()
    deferredResizeWorkItem = nil
    immediateDeferredResizeWorkItem?.cancel()
    immediateDeferredResizeWorkItem = nil
    childExitReport = nil
    didEmitProcessExit = true
    closeSSHSessionIfNeeded()
    pendingSSHLaunch = nil
    sshOutputBridge = nil
    sshSessionBox = nil
    state = .destroyed
    stateBeforeClose = nil
    viewState.onClose = nil
    view.delegate = nil
    view.controller = nil
    view.setSurfaceVisible(false)
    delegate = nil
  }

  func closeSSHSessionIfNeeded() {
    guard let session = sshSession else {
      return
    }

    sshSession = nil
    sshSessionBox?.clearSession()
    session.close()
  }

  func clearSSHSessionAfterExit() {
    sshSession = nil
    sshSessionBox?.clearSession()
  }
}

private struct GhosttyPendingSSHLaunch {
  var request: SSHTerminalLaunchRequest
  var terminalSession: InMemoryTerminalSession
  var outputBridge: SSHTerminalOutputReceiving
  var sessionBox: HostManagedSSHTerminalSessionBox
}

final class HostManagedSSHTerminalSessionBox: @unchecked Sendable {
  private let lock = NSLock()
  private var session: HostManagedSSHTerminalSession?

  func setSession(_ session: HostManagedSSHTerminalSession) {
    lock.lock()
    self.session = session
    lock.unlock()
  }

  func clearSession() {
    lock.lock()
    session = nil
    lock.unlock()
  }

  func write(_ data: Data) {
    lock.lock()
    let session = session
    lock.unlock()
    session?.write(data)
  }

  func resize(_ viewport: InMemoryTerminalViewport) {
    lock.lock()
    let session = session
    lock.unlock()
    session?.resize(viewport)
  }
}

@MainActor
private final class IbudoGhosttyTerminalView: TerminalView {
  private let paneContentID: PaneContentID
  private weak var adapter: GhosttyTerminalRuntimeAdapter?

  init(
    frame: NSRect,
    paneContentID: PaneContentID,
    adapter: GhosttyTerminalRuntimeAdapter
  ) {
    self.paneContentID = paneContentID
    self.adapter = adapter
    super.init(frame: frame)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidMoveToWindow() {
    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func layout() {
    super.layout()
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    adapter?.scheduleDeferredResize(for: paneContentID)
    retrySurfaceCreationIfReady()
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      adapter?.terminalObservedFocusChanged(paneContentID, focused: true)
    }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      adapter?.terminalObservedFocusChanged(paneContentID, focused: false)
    }
    return result
  }

  private func performSurfaceCreationOperation(_ operation: () -> Void) {
    operation()
    adapter?.surfaceCreationAttemptFinished(for: paneContentID)
  }

  private func retrySurfaceCreationIfReady() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    adapter?.scheduleSurfaceCreationRetryIfReady(for: paneContentID)
  }

  fileprivate func retrySurfaceCreationFromAdapter() {
    guard adapter?.shouldAttemptSurfaceCreation(for: paneContentID) == true else {
      return
    }

    performSurfaceCreationOperation {
      super.viewDidMoveToWindow()
    }
  }

  fileprivate func applyDeferredResizeFromAdapter() {
    layoutSubtreeIfNeeded()
    fitToSize()
    retrySurfaceCreationIfReady()
  }
}

private extension TerminalProgressState {
  var ibudoMetadataState: TerminalMetadataProgressState {
    switch self {
    case .remove:
      .none
    case .set:
      .set
    case .error:
      .error
    case .indeterminate:
      .indeterminate
    case .pause:
      .paused
    }
  }
}

@MainActor
private final class GhosttyTerminalDelegate: TerminalSurfaceTitleDelegate,
  TerminalSurfaceGridResizeDelegate,
  TerminalSurfaceFocusDelegate,
  TerminalSurfaceCloseDelegate,
  TerminalSurfaceChildExitDelegate,
  TerminalSurfaceBellDelegate,
  TerminalSurfaceProgressReportDelegate,
  TerminalSurfaceCommandFinishedDelegate,
  TerminalSurfaceDesktopNotificationDelegate,
  TerminalSurfacePwdDelegate,
  TerminalSurfaceLifecycleDelegate
{
  private weak var adapter: GhosttyTerminalRuntimeAdapter?
  private weak var handle: GhosttyTerminalHandle?
  private weak var viewState: TerminalViewState?

  init(
    adapter: GhosttyTerminalRuntimeAdapter,
    handle: GhosttyTerminalHandle,
    viewState: TerminalViewState
  ) {
    self.adapter = adapter
    self.handle = handle
    self.viewState = viewState
  }

  func terminalDidChangeTitle(_ title: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidChangeTitle(title)
    adapter?.terminalDidChangeTitle(handle.paneContentID, title: title)
  }

  func terminalDidResize(_ size: TerminalGridMetrics) {
    guard isCurrent else { return }
    viewState?.terminalDidResize(size)
  }

  func terminalDidChangeFocus(_ focused: Bool) {
    guard isCurrent else { return }
    viewState?.terminalDidChangeFocus(focused)
  }

  func terminalDidClose(processAlive: Bool) {
    guard let handle, acceptsTerminalCloseCallback else {
      return
    }
    viewState?.terminalDidClose(processAlive: processAlive)
    adapter?.terminalDidClose(handle.paneContentID, processAlive: processAlive)
  }

  func terminalDidRingBell() {
    guard isCurrent else { return }
    viewState?.terminalDidRingBell()
  }

  func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidFinishCommand(exitCode: exitCode, durationNanos: durationNanos)
    adapter?.terminalDidFinishCommand(
      handle.paneContentID,
      exitCode: exitCode,
      durationNanos: durationNanos
    )
  }

  func terminalDidReceiveChildExit(exitCode: UInt32, runtimeMilliseconds: UInt64) {
    guard let handle, acceptsTerminalCloseCallback else {
      return
    }
    viewState?.terminalDidReceiveChildExit(
      exitCode: exitCode,
      runtimeMilliseconds: runtimeMilliseconds
    )
    adapter?.terminalDidReceiveChildExit(
      handle.paneContentID,
      exitCode: Int32(clamping: exitCode),
      runtimeMilliseconds: runtimeMilliseconds
    )
  }

  func terminalDidRequestDesktopNotification(title: String, body: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidRequestDesktopNotification(title: title, body: body)
    adapter?.terminalDidRequestDesktopNotification(
      handle.paneContentID,
      title: title,
      body: body
    )
  }

  func terminalDidReportProgress(state: TerminalProgressState, percent: Int?) {
    guard let handle, isCurrent else { return }
    adapter?.terminalDidReportProgress(handle.paneContentID, state: state, percent: percent)
  }

  func terminalDidChangeWorkingDirectory(_ path: String) {
    guard let handle, isCurrent else { return }
    viewState?.terminalDidChangeWorkingDirectory(path)
    adapter?.terminalDidChangeWorkingDirectory(handle.paneContentID, path: path)
  }

  func terminalDidAttachSurface(_ surface: TerminalSurface) {
    guard let handle, isCurrent else {
      return
    }
    viewState?.terminalDidAttachSurface(surface)
    adapter?.terminalDidAttachSurface(handle.paneContentID)
  }

  func terminalDidDetachSurface() {
    guard let handle, isCurrent else {
      return
    }
    viewState?.terminalDidDetachSurface()
    adapter?.terminalDidDetachSurface(handle.paneContentID)
  }

  private var isCurrent: Bool {
    handle?.isLive == true
  }

  private var acceptsTerminalCloseCallback: Bool {
    handle?.acceptsTerminalCloseCallback == true
  }
}

private extension TerminalKeyInputModifiers {
  var ghosttyModifiers: TerminalInputModifiers {
    var modifiers = TerminalInputModifiers()
    if contains(.shift) {
      modifiers.insert(.shift)
    }
    if contains(.control) {
      modifiers.insert(.ctrl)
    }
    if contains(.option) {
      modifiers.insert(.alt)
    }
    if contains(.command) {
      modifiers.insert(.super_)
    }
    return modifiers
  }
}
