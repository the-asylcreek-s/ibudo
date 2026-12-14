import AppKit
import CoreGraphics
import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore

@MainActor
public final class GhosttyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  SSHSecretDeliveringAdapter,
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
  TerminalAcknowledgedClipboardPasteDeliveringAdapter,
  TerminalKeyInputDeliveringAdapter,
  TerminalRenderingVisibilityAdapter
{
  internal var confirmProgrammaticPaste: @MainActor (String) -> Bool = terminalConfirmUnsafePaste
  internal var imagePasteHandler: (@MainActor (PaneContentID) -> Bool)?
  /// Opens a clicked file path for a pane; false leaves it to the external opener.
  internal var openPathHandler: (@MainActor (PaneContentID, String) async -> Bool)?
  internal var openURLRewriteHandler: (@MainActor (PaneContentID, String) -> String?)?
  internal var openExternalURL: @MainActor (String, Bool) -> Void = {
    terminalOpenExternalURL($0, ghosttyFile: $1)
  }
  internal var forwardedPasteHandler: (@MainActor (PaneContentID, NSPasteboard) -> Bool)?
  public var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  public var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  public var lifecycleHandler:
    (
      @MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void
    )?
  /// Requests reconnection of the server owning this adapter.
  public var forwardedReconnectHandler: (@MainActor (PaneContentID) -> Void)?
  /// Reads the pane's current directory when replacing a lost forwarded shell.
  public var forwardedShellCWDProvider: (@MainActor (PaneContentID) -> String?)?
  public var observedFocusHandler: TerminalObservedFocusHandler?
  public var workingDirectoryHandler: TerminalWorkingDirectoryHandler?
  public var metadataHandler: TerminalMetadataHandler?
  internal let closeConfirmationPredicate: @MainActor (PaneContentID, TerminalView) -> Bool
  internal let surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy
  internal let shellIntegrationResourcesURL: URL?
  internal let shellIntegrationProcessEnvironment: [String: String]
  internal let shellIntegrationFileExists: (String) -> Bool
  internal let sshSessionFactory: SSHTerminalSessionFactory
  internal let configRenderer = TerminalConfigSandwichRenderer()

  internal let serverConnection: ServerConnection
  internal let makeLocalServerStatusView: LocalServerStatusViewFactory?

  internal var handles: [PaneContentID: GhosttyTerminalHandle] = [:] {
    didSet { releaseControllerLeasesOfRemovedHandles() }
  }
  internal let controllerPool = GhosttyControllerPool()
  internal private(set) var controllerLeases: [PaneContentID: GhosttyPooledController] = [:]
  internal var retiredHosts: [PaneContentID: NSView] = [:]
  internal var failedHosts: [PaneContentID: NSView] = [:]

  /// Builds the app-themed view covering a pane while its server terminal is unavailable.
  public typealias LocalServerStatusViewFactory =
    @MainActor (_ message: String, _ actionTitle: String?, _ action: (() -> Void)?) -> NSView

  public init(
    serverConnection: ServerConnection,
    makeServerStatusView: @escaping LocalServerStatusViewFactory,
    shellIntegrationResourcesURL: URL? = Bundle.main.resourceURL,
    shellIntegrationProcessEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    shellIntegrationFileExists: @escaping (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    }
  ) {
    self.serverConnection = serverConnection
    makeLocalServerStatusView = makeServerStatusView
    surfaceReadinessPolicy = .production
    closeConfirmationPredicate = Self.ghosttyNeedsCloseConfirmation
    self.shellIntegrationResourcesURL = shellIntegrationResourcesURL
    self.shellIntegrationProcessEnvironment = shellIntegrationProcessEnvironment
    self.shellIntegrationFileExists = shellIntegrationFileExists
    sshSessionFactory = FoundationSSHTerminalSessionFactory()
  }

  internal init(
    localServerSocketPath: String,
    surfaceReadinessPolicy: GhosttySurfaceReadinessPolicy = .production,
    closeConfirmationPredicate: @MainActor @escaping (PaneContentID, TerminalView) -> Bool =
      GhosttyTerminalRuntimeAdapter.ghosttyNeedsCloseConfirmation,
    sshSessionFactory: SSHTerminalSessionFactory = FoundationSSHTerminalSessionFactory()
  ) {
    serverConnection = .local(LocalServerService(socketPath: localServerSocketPath))
    makeLocalServerStatusView = nil
    self.surfaceReadinessPolicy = surfaceReadinessPolicy
    self.closeConfirmationPredicate = closeConfirmationPredicate
    shellIntegrationResourcesURL = Bundle.main.resourceURL
    shellIntegrationProcessEnvironment = ProcessInfo.processInfo.environment
    shellIntegrationFileExists = { FileManager.default.fileExists(atPath: $0) }
    self.sshSessionFactory = sshSessionFactory
  }

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareServerViewer(request)
  }

  func prepareServerViewer(
    _ request: LocalTerminalLaunchRequest,
    managedResource: ServerSSHConnectionResource? = nil,
    managedGeneration: SSHProcessGeneration? = nil
  ) -> TerminalAdapterPrepareResult {
    let local = serverConnection.isLocal
    if case .forwarded(let endpoint) = serverConnection, let managedResource,
      !endpoint.matches(managedResource.owner)
    {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    }
    if let handle = handles[request.paneContentID] {
      return .prepared(request.paneContentID, state: handle.state)
    }

    let shellIntegrationStatus: TerminalShellIntegrationStatus =
      local && managedResource == nil ? shellIntegrationStatus(for: request) : .disabled
    let baseEnvironment = local ? GhosttyLaunchEnvironment.sanitized(request.environment) : [:]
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
    let effectiveConfiguration = launchConfiguration(
      request.effectiveConfiguration,
      baseEnvironment: baseEnvironment,
      launchEnvironment: launchEnvironment
    )
    let (viewState, controllerLease) = makeViewState(
      source: Self.configSource(for: effectiveConfiguration))
    // Constructing the controller above initializes Ghostty's process locale.
    let serverEnvironment =
      local && managedResource == nil && request.workspaceID == nil
      ? LocalServerLaunchEnvironment.make(
        inherited: shellIntegrationProcessEnvironment,
        initializedLanguage: getenv("LANG").map { String(cString: $0) },
        overrides: launchEnvironment
      ) : [:]
    let viewerCWD = local ? request.requestedCWD : nil
    let launchCWD = request.workspaceID == nil ? (local ? viewerCWD : request.remoteCWD) : request.requestedCWD
    let localServerSession = LocalServerTerminalSession(
      serverConnection: serverConnection,
      terminalID: managedResource?.terminalID ?? request.paneContentID.rawValue,
      cwd: managedResource == nil ? launchCWD : nil,
      environment: serverEnvironment,
      managedResource: managedResource.map {
        .init(connectionID: $0.connectionID, generation: $0.generation)
      },
      paneIdentity: request.workspaceID.map {
        .init(workspaceID: $0, workspaceTabID: request.workspaceTabID, paneIndex: request.paneIndex)
      },
      environmentOverrides: GhosttyLaunchEnvironment.sanitized(request.environmentOverrides)
    )
    let options = TerminalSurfaceOptions(
      backend: .inMemory(localServerSession.memory),
      workingDirectory: viewerCWD,
      context: .split,
      suppressFileExportPaste: !local || managedResource != nil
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
    handle.localServerSession = localServerSession
    localServerSession.onPresentationGridChanged = { [weak terminalView] in
      terminalView?.applyPaneFrame()
    }
    if !local, managedResource == nil {
      localServerSession.recoveryDirectory = { [weak self] in
        self?.forwardedShellCWDProvider?(request.paneContentID)
      }
      // Ghostty's presentation callback filters OSC 7 by the viewer's hostname.
      localServerSession.onForwardedWorkingDirectory = { [weak self] uri in
        self?.emitMetadata(request.paneContentID, .workingDirectory(uri))
      }
    }
    handle.managedSSHResource = managedResource
    handle.managedSSHProcessGeneration = managedGeneration
    if let makeStatusView = makeLocalServerStatusView {
      localServerSession.onConnectionStatus = { [weak terminalView] message in
        terminalView?.showConnectionStatus(message.map { makeStatusView($0, nil, nil) })
      }
      localServerSession.onRecreateFailed = {
        [weak terminalView, weak localServerSession] message in
        terminalView?.showConnectionStatus(
          makeStatusView(
            "Couldn't start a new shell after the local server stopped.\n\(message)",
            "Start New Shell"
          ) {
            // The overlay swallows the click that would normally focus this pane.
            terminalView?.window?.makeFirstResponder(terminalView)
            localServerSession?.startNewShell()
          })
      }
      localServerSession.onSnapshotTooLarge = { [weak terminalView, weak localServerSession] in
        terminalView?.showConnectionStatus(
          makeStatusView(
            "Scrollback is too large to restore. Lower scrollback-limit and start a new terminal.",
            "Retry"
          ) {
            terminalView?.window?.makeFirstResponder(terminalView)
            localServerSession?.retryAttach()
          })
      }

    }
    localServerSession.onForwardedStatus = {
      [weak self, weak terminalView, weak localServerSession, paneID = request.paneContentID] status
      in
      guard let self, let terminalView, let localServerSession else { return }
      terminalView.showConnectionStatus(
        status.flatMap {
          makeForwardedStatusView($0, for: paneID, view: terminalView, session: localServerSession)
        })
    }
    localServerSession.controller = viewState.controller
    localServerSession.onExit = { [weak self, weak handle] report in
      guard let self, let handle, handle.isLive else { return }
      handle.childExitReport = report
      self.emitProcessExitIfNeeded(for: handle)
    }
    handles[request.paneContentID] = handle
    installControllerLease(controllerLease, for: request.paneContentID)
    retiredHosts[request.paneContentID] = nil
    failedHosts[request.paneContentID] = nil
    emitMetadata(request.paneContentID, .shellIntegrationStatus(shellIntegrationStatus))

    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  /// Panes whose launch configuration resolves to one source share a single Ghostty app.
  /// The caller binds the returned lease after inserting `handles[paneContentID]` so an
  /// intervening `handles.didSet` cannot release an in-flight lease early.
  private func makeViewState(
    source: TerminalController.ConfigSource
  ) -> (TerminalViewState, GhosttyPooledController) {
    let lease = controllerPool.acquire(source: source)
    return (TerminalViewState(controller: lease.controller), lease)
  }

  private func installControllerLease(
    _ lease: GhosttyPooledController, for paneContentID: PaneContentID
  ) {
    if let stale = controllerLeases.removeValue(forKey: paneContentID) {
      controllerPool.release(stale)
    }
    controllerLeases[paneContentID] = lease
  }

  /// A destroyed pane lets go of its controller; the last one out retires it.
  private func releaseControllerLeasesOfRemovedHandles() {
    for (paneContentID, lease) in controllerLeases where handles[paneContentID] == nil {
      controllerLeases[paneContentID] = nil
      controllerPool.release(lease)
    }
  }

  func forwardedUploadAttachment(
    _ paneID: PaneContentID, requireInput: Bool
  ) -> SSHProcessGeneration? {
    guard !serverConnection.isLocal, let handle = handles[paneID], handle.isLive,
      handle.childExitReport == nil, let session = handle.localServerSession,
      session.managedResource == nil, !session.canStartNewShell,
      !requireInput || session.acceptsInput
    else { return nil }
    return session.transferIdentity
  }

  public func forwardedTerminalStatus(for paneContentID: PaneContentID) -> ForwardedTerminalStatus?
  {
    handles[paneContentID]?.localServerSession?.forwardedStatus
  }

  private func makeForwardedStatusView(
    _ status: ForwardedTerminalStatus, for paneContentID: PaneContentID,
    view: TerminalView, session: LocalServerTerminalSession
  ) -> NSView? {
    guard let makeStatusView = makeLocalServerStatusView else { return nil }
    switch status {
    case .offline:
      return makeStatusView("Remote server offline.", "Reconnect") { [weak self] in
        self?.forwardedReconnectHandler?(paneContentID)
      }
    case .updateRequired:
      return makeStatusView(ForwardedTerminalError.updateRequired.localizedDescription, nil, nil)
    case .launchFailed(let error):
      return makeStatusView("Couldn't start a remote shell.\n\(error)", "Retry") { [weak view, weak session] in
        view?.window?.makeFirstResponder(view)
        guard let session else { return }
        if session.canStartNewShell { session.startNewShell() } else { session.retryAttach() }
      }
    case .snapshotTooLarge:
      return makeStatusView(
        "Scrollback is too large to restore. Lower scrollback-limit and start a new terminal.",
        "Retry"
      ) { [weak view, weak session] in
        view?.window?.makeFirstResponder(view)
        session?.retryAttach()
      }
    }
  }

  public func prepareSSHTerminal(
    _ request: SSHTerminalLaunchRequest
  ) -> TerminalAdapterPrepareResult {
    guard serverConnection.isLocal else {
      return .failed(TerminalRuntimeFailure(
        code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    }
    if let handle = handles[request.paneContentID] {
      return .prepared(request.paneContentID, state: handle.state)
    }

    let baseEnvironment = GhosttyLaunchEnvironment.sanitized(request.environment)
    let effectiveConfiguration = launchConfiguration(
      request.effectiveConfiguration,
      baseEnvironment: baseEnvironment,
      launchEnvironment: baseEnvironment
    )
    let (viewState, controllerLease) = makeViewState(
      source: Self.configSource(for: effectiveConfiguration))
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
    let hostPresentedChildExitCodes: Set<UInt32>
    if case .profile = request.launchIdentity {
      hostPresentedChildExitCodes = [255]
    } else {
      hostPresentedChildExitCodes = []
    }
    let options = TerminalSurfaceOptions(
      backend: .inMemory(terminalSession),
      workingDirectory: nil,
      context: .split,
      hostPresentedChildExitCodes: hostPresentedChildExitCodes,
      suppressFileExportPaste: true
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
    installControllerLease(controllerLease, for: request.paneContentID)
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
    // Mirror the pane's reported directory, which applies the same policy.
    if serverConnection.isLocal,
      let localServerSession = handles[paneContentID]?.localServerSession,
      case .accepted(let cwd) = TerminalMetadataPolicy().acceptWorkingDirectory(path)
    {
      localServerSession.cwd = cwd
    }
    guard serverConnection.isLocal
      || handles[paneContentID]?.localServerSession?.managedResource != nil
    else { return }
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
    if let terminalView = handle.view as? IbudoGhosttyTerminalView {
      let origin = terminalView.superview?.bounds.origin ?? terminalView.frame.origin
      terminalView.updatePaneFrame(
        NSRect(origin: origin, size: size), flipped: terminalView.superview?.isFlipped ?? false)
    } else {
      handle.view.setFrameSize(size)
    }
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
    let source = Self.configSource(for: reloadConfiguration)
    let didApply: Bool
    if let lease = controllerLeases[paneContentID] {
      switch controllerPool.reload(lease, to: source, for: paneContentID) {
      case .applied(let applied):
        didApply = applied
      case .reacquired(let next, let applied):
        controllerLeases[paneContentID] = next
        // Update session controller before swapping the view controller: setting `view.controller`
        // tears down and rebuilds the Ghostty surface synchronously, firing `detachSurface()` and
        // `attachSurface()`, which re-attaches `localServerSession` and replays the server snapshot.
        handle.localServerSession?.controller = next.controller
        handle.viewState.replaceController(next.controller)
        handle.view.controller = next.controller
        didApply = applied
      }
    } else {
      // Imported files can change without changing the generated config or its fingerprint.
      didApply = handle.viewState.controller.updateConfigSource(source)
    }
    guard didApply else {
      return .failed(
        TerminalConfigReloadFailure(
          paneContentID: paneContentID,
          diagnosticCode: "terminal_config_runtime_rejected",
          message: "Terminal runtime rejected generated configuration."
        ))
    }

    handle.effectiveConfiguration = withImportWarnings(
      reloadConfiguration, controller: handle.viewState.controller)
    return .applied(paneContentID, fingerprint: reloadConfiguration.fingerprint)
  }

  public func canAcknowledgeClipboardPaste(to paneContentID: PaneContentID) -> Bool {
    handles[paneContentID]?.localServerSession?.canTrackPaste == true
  }

  public func pasteFromClipboard(
    to paneContentID: PaneContentID, onTimeout: @escaping () -> Void,
    acknowledge: @escaping (TerminalPasteAcknowledgement) -> Void
  ) -> Bool {
    guard let session = handles[paneContentID]?.localServerSession else { return false }
    return session.trackPaste(start: { id in
      pasteFromClipboard(to: paneContentID, trackedBy: (session.memory, id))
    }, onTimeout: onTimeout, finish: acknowledge)
  }

  public func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    pasteFromClipboard(to: paneContentID, trackedBy: nil)
  }

  private func pasteFromClipboard(
    to paneContentID: PaneContentID, trackedBy tracking: (memory: InMemoryTerminalSession, id: UInt64)?
  ) -> Bool {
    guard let handle = handles[paneContentID], handle.state == .running,
      serverConnection.isLocal || handle.localServerSession?.acceptsInput == true
    else {
      return false
    }

    guard let delegate = handle.delegate, delegate.capturePasteConfirmation == nil else { return false }
    var confirmation: TerminalClipboardConfirmationRequest?
    delegate.capturePasteConfirmation = { confirmation = $0 }
    defer { delegate.capturePasteConfirmation = nil }
    handle.localServerSession?.claimSizeForUserInput()
    let invoke = {
      Self.deliverClipboardPaste(to: paneContentID, invokeBinding: handle.view.performBindingAction)
    }
    let started = if let tracking {
      tracking.memory.withTrackedPaste(id: tracking.id, perform: invoke) ?? false
    } else {
      invoke()
    }
    guard let confirmation else { return started }
    // A started clipboard request may still be waiting for approval. Prompt after the binding returns.
    let allowed = started && confirmProgrammaticPaste(confirmation.contents)
      && handles[paneContentID] === handle && handle.state == .running
      && (serverConnection.isLocal || handle.localServerSession?.acceptsInput == true)
    if allowed, let tracking {
      return tracking.memory.withTrackedPaste(id: tracking.id) {
        confirmation.respond(allow: true)
        return true
      } ?? false
    }
    confirmation.respond(allow: allowed)
    return allowed
  }

  static func deliverClipboardPaste(
    to _: PaneContentID,
    invokeBinding: (String) -> Bool
  ) -> Bool {
    invokeBinding("paste_from_clipboard")
  }

  public func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID)
    -> TerminalKeyDeliveryResult
  {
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
    guard serverConnection.isLocal || handle.localServerSession?.acceptsInput == true else {
      return .unavailable(
        paneContentID,
        reason: "Remote terminal is unavailable.",
        diagnosticCode: "terminal_key_remote_unavailable"
      )
    }
    return TerminalKeyInputDelivery.deliver(
      key,
      to: paneContentID,
      sendKeyEvent: { event in
        handle.localServerSession?.claimSizeForUserInput()
        return handle.view.sendKey(
          appKitKeyCode: event.keyCode,
          modifiers: event.modifiers.ghosttyModifiers
        )
      }
    )
  }

}
