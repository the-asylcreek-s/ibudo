import AppKit
import IbudoCore

struct PendingFocusIntent {
  let paneContentID: PaneContentID
  let intendedWindowID: String?
  /// Set for panes focused before preparation, whose host can attach seconds later.
  var yieldsToTextInput = false
}

struct PendingSSHRemoteCWDTransition {
  let transition: SSHRemoteCWDStoreTransition
  let binding: SSHRemoteCWDProcessBinding
  let generation: SSHCapabilityConnectionGeneration
}

@MainActor
public final class TerminalRuntimeRegistry {
  public var deferUserCloseToLayout: ((PaneContentID) -> Bool)?
  internal let imagePasteCoordinator = SSHImagePasteCoordinator()
  internal let adapter: TerminalRuntimeAdapter
  internal let pasteboard: TerminalPasteboard
  internal let traceRecorder: TerminalRuntimeTraceRecorder?
  internal let sshProcessLifecycleStore = SSHProcessLifecycleStore()
  internal let sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)?
  internal var sshRemoteCWDBindings: [PaneContentID: SSHRemoteCWDProcessBinding] = [:]
  internal var sshRemoteCapabilityGenerations: [PaneContentID: SSHCapabilityConnectionGeneration] =
    [:]
  internal var sshStartupProgressSnapshots: [PaneContentID: SSHStartupProgress] = [:]
  internal var sshStartupDeadlineTasks: [PaneContentID: Task<Void, Never>] = [:]
  internal var sshStartupProgressHandler: (@MainActor (PaneContentID, SSHStartupProgress) -> Void)?
  internal var sshRemoteCapabilitySnapshots: [PaneContentID: SSHRemoteCapabilitySnapshot] = [:]
  internal var pendingRemoteToolSnapshots:
    [PaneContentID: (
      snapshot: RemoteToolProviderSnapshot, revision: UInt64,
      generation: SSHCapabilityConnectionGeneration
    )] = [:]
  internal var remoteToolPublicationRevisions: [PaneContentID: UInt64] = [:]
  internal var remoteToolTransitionRevisions: [PaneContentID: UInt64] = [:]
  internal var remoteToolSnapshots: [PaneContentID: RemoteToolProviderSnapshot] = [:]
  internal var remoteCommentHandler:
    (@MainActor (RemoteNvimCommentRequest) async -> RemoteNvimCommentResult)?
  internal var remoteToolTransitionHandler:
    (@MainActor (PaneContentID, RemoteToolProviderSnapshot?) -> Void)?
  internal var sshRemoteCWDSnapshots: [PaneContentID: SSHRemoteCWDSnapshot] = [:]
  internal var sshRemoteCWDTransitionRevisions: [PaneContentID: UInt64] = [:]
  internal var pendingSSHRemoteCWDTransitions: [PaneContentID: PendingSSHRemoteCWDTransition] = [:]
  internal var remoteToolDiagnosticHistory = RemoteToolDiagnosticHistory()
  internal var entries: [PaneContentID: Entry] = [:]
  internal var hostViews: [PaneContentID: NSView] = [:]
  internal var managedSSHFilesRequest:
    (@Sendable (ServerSSHConnectionResource, String, Data) async throws -> RemoteCapabilityFrame)?
  internal var managedSSHGitTransport:
    (
      @MainActor (ServerSSHConnectionResource, String, GitRemoteExecutionReceipt) throws ->
        any GitRemoteTransporting
    )?
  internal var managedSSHTransferRequest:
    (@Sendable (
      ServerSSHConnectionResource, String, String, Data, (@Sendable () async throws -> Void)?
    ) async throws -> Data)?
  internal let managedSSHRemoteTools = ManagedSSHRemoteToolCoordinator()
  internal var remoteFilesFocusRevision: UInt64 = 0
  internal var focusedPaneContentID: PaneContentID? {
    didSet {
      if oldValue != focusedPaneContentID { remoteFilesFocusRevision &+= 1 }
    }
  }
  internal var pendingFocusIntent: PendingFocusIntent?
  public private(set) weak var mainWindow: NSWindow?
  internal var focusRealizedHandler: (@MainActor (PaneContentID, String) -> Void)?
  internal var paneFocusedHandler: (@MainActor (PaneContentID) -> Void)?
  internal var observedFocusHandler: (@MainActor (PaneContentID) -> Void)?
  internal var observedFocusEligibility: @MainActor (PaneContentID) -> Bool = { _ in true }
  internal var metadataHandler: TerminalMetadataHandler?
  internal var sshProcessTransitionHandler: SSHProcessTransitionHandler?
  internal var sshRemoteCapabilityTransitionHandler:
    (@MainActor (PaneContentID, SSHRemoteCapabilitySnapshot) -> Void)?
  internal var sshRemoteCWDTransitionHandler:
    (@MainActor (PaneContentID, SSHRemoteCWDSnapshot?) -> Void)?
  internal var isApplyingProgrammaticFocus = false

  public init(
    adapter: TerminalRuntimeAdapter,
    sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)? = nil,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil
  ) {
    self.adapter = adapter
    self.sshRemoteCapabilityRuntime = sshRemoteCapabilityRuntime
    pasteboard = AppKitTerminalPasteboard()
    self.traceRecorder = traceRecorder
    bindSSHProcessLifecycleStore()
    bindProcessExitHandler { [weak self] paneContentID, report in
      self?.processExited(paneContentID, report: report)
    }
    bindLifecycleHandler { [weak self] paneContentID, state, failureCode in
      self?.surfaceLifecycleChanged(
        paneContentID,
        state: state,
        failureCode: failureCode
      )
    }
    bindSSHProcessEvidenceHandler()
    bindAdapterObservedFocusHandler()
    bindAdapterMetadataHandler()
    bindImagePasteInput()
  }

  public var focusedPaneID: PaneContentID? {
    focusedPaneContentID
  }

  public func isFocusRealized(_ paneContentID: PaneContentID) -> Bool {
    guard focusedPaneContentID == paneContentID,
      let target = hostViews[paneContentID],
      let window = target.window
    else {
      return false
    }
    return Self.firstResponder(window.firstResponder, represents: target)
  }

  public func isFocusRealized(
    _ paneContentID: PaneContentID,
    in expectedWindow: NSWindow
  ) -> Bool {
    guard focusedPaneContentID == paneContentID,
      let target = hostViews[paneContentID],
      let window = target.window,
      window === expectedWindow
    else {
      return false
    }
    return Self.firstResponder(window.firstResponder, represents: target)
  }

  public init(
    adapter: TerminalRuntimeAdapter,
    pasteboard: TerminalPasteboard,
    sshRemoteCapabilityRuntime: (any SSHRemoteCapabilityRuntimeManaging)? = nil,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil
  ) {
    self.adapter = adapter
    self.pasteboard = pasteboard
    self.sshRemoteCapabilityRuntime = sshRemoteCapabilityRuntime
    self.traceRecorder = traceRecorder
    bindSSHProcessLifecycleStore()
    bindProcessExitHandler { [weak self] paneContentID, report in
      self?.processExited(paneContentID, report: report)
    }
    bindLifecycleHandler { [weak self] paneContentID, state, failureCode in
      self?.surfaceLifecycleChanged(
        paneContentID,
        state: state,
        failureCode: failureCode
      )
    }
    bindSSHProcessEvidenceHandler()
    bindAdapterObservedFocusHandler()
    bindAdapterMetadataHandler()
    bindImagePasteInput()
  }

  public func bindProcessExitHandler(
    _ handler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  ) {
    guard let processExitAdapter = adapter as? TerminalProcessExitReportingAdapter else {
      return
    }
    processExitAdapter.processExitHandler = handler
  }

  public func bindLifecycleHandler(
    _ handler: (
      @MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void
    )?
  ) {
    guard let lifecycleAdapter = adapter as? TerminalLifecycleReportingAdapter else {
      return
    }
    lifecycleAdapter.lifecycleHandler = handler
  }

  public func bindSSHProcessTransitionHandler(_ handler: SSHProcessTransitionHandler?) {
    sshProcessTransitionHandler = handler
  }

  public func sshProcessSnapshot(
    for paneContentID: PaneContentID
  ) -> SSHProcessLifecycleSnapshot? {
    sshProcessLifecycleStore.snapshot(for: paneContentID)
  }

  @discardableResult
  public func recordSSHProcessExit(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) -> Bool {
    guard let snapshot = sshProcessLifecycleStore.snapshot(for: paneContentID) else {
      return false
    }
    return sshProcessLifecycleStore.apply(
      .exited(
        status: report.status,
        runtimeDurationNanos: report.runtimeDurationNanos
      ),
      paneContentID: paneContentID,
      generation: snapshot.generation
    ) != nil
  }

  internal func bindSSHProcessEvidenceHandler() {
    guard let evidenceAdapter = adapter as? SSHProcessEvidenceReportingAdapter else {
      return
    }
    evidenceAdapter.sshProcessEvidenceHandler = { [weak self] paneContentID, generation, evidence in
      self?.sshProcessLifecycleStore.apply(
        evidence,
        paneContentID: paneContentID,
        generation: generation
      )
    }
  }

  internal func bindSSHProcessLifecycleStore() {
    sshProcessLifecycleStore.transitionHandler = { [weak self] paneContentID, snapshot in
      self?.updateSSHStartupProcess(snapshot, for: paneContentID)
      self?.recordSSHProcessTransition(paneContentID, snapshot: snapshot)
      self?.sshProcessTransitionHandler?(paneContentID, snapshot)
      switch snapshot.state {
      case .exited, .cancelled, .launchFailed:
        self?.endSSHProcessRemoteCapability(for: paneContentID)
      case .notStarted, .launching, .running:
        break
      }
    }
  }

  public func bindPaneFocusedHandler(_ handler: (@MainActor (PaneContentID) -> Void)?) {
    paneFocusedHandler = handler
  }

  public func bindObservedFocusHandler(
    _ handler: (@MainActor (PaneContentID) -> Void)?
  ) {
    observedFocusHandler = handler
  }

  public func bindObservedFocusEligibility(
    _ eligibility: @escaping @MainActor (PaneContentID) -> Bool
  ) {
    observedFocusEligibility = eligibility
  }

  public func bindFocusRealizedHandler(
    _ handler: (@MainActor (PaneContentID, String) -> Void)?
  ) {
    focusRealizedHandler = handler
  }

  public func bindMainWindow(_ window: NSWindow) {
    mainWindow = window
    guard pendingFocusIntent?.intendedWindowID == "main-window",
      let paneContentID = pendingFocusIntent?.paneContentID
    else {
      return
    }
    hostDidAttach(paneContentID)
  }

  public func bindWorkingDirectoryHandler(_ handler: TerminalWorkingDirectoryHandler?) {
    guard let workingDirectoryAdapter = adapter as? TerminalWorkingDirectoryReportingAdapter else {
      return
    }
    workingDirectoryAdapter.workingDirectoryHandler = handler
  }

  public func bindMetadataHandler(_ handler: TerminalMetadataHandler?) {
    metadataHandler = handler
  }

  public func metadataSnapshot(for paneContentID: PaneContentID) -> TerminalMetadataSnapshot? {
    entries[paneContentID]?.metadataSnapshot
  }

  public func updateMetadataSnapshot(
    for paneContentID: PaneContentID,
    _ update: (inout TerminalMetadataSnapshot) -> Void
  ) {
    guard var entry = entries[paneContentID] else {
      return
    }

    update(&entry.metadataSnapshot)
    entries[paneContentID] = entry
  }

  public func updateRuntimeMetadataSnapshot(
    for paneContentID: PaneContentID,
    _ update: (inout TerminalRuntimeMetadataSnapshot) -> Void
  ) {
    guard var entry = entries[paneContentID] else {
      return
    }

    update(&entry.runtimeMetadataSnapshot)
    entries[paneContentID] = entry
  }

  public func updatePanePresentation(
    for paneContentID: PaneContentID,
    titleSource: TerminalTitleSource,
    hasUserTitleOverride: Bool
  ) {
    guard var entry = entries[paneContentID] else {
      return
    }

    entry.titleSourceOverride = titleSource
    entry.hasUserTitleOverride = hasUserTitleOverride
    entries[paneContentID] = entry
  }

  public func prepareLocalTerminal(_ request: LocalTerminalLaunchRequest) -> TerminalPrepareResult {
    if let entry = entries[request.paneContentID] {
      return entry.prepareResult
    }

    entries[request.paneContentID] = Entry(
      paneContentID: request.paneContentID,
      state: .recorded,
      workspaceTabID: request.workspaceTabID,
      requestedCWD: request.requestedCWD,
      metadataSnapshot: TerminalMetadataSnapshot(requestedCWD: request.requestedCWD)
    )

    let adapterResult = adapter.prepare(request)
    var metadataSnapshot =
      entries[request.paneContentID]?.metadataSnapshot
      ?? TerminalMetadataSnapshot(requestedCWD: request.requestedCWD)
    if metadataSnapshot.requestedCWD.isEmpty {
      metadataSnapshot.requestedCWD = request.requestedCWD
    }
    let prepareResult: TerminalPrepareResult

    switch adapterResult {
    case .running(let paneContentID):
      prepareResult = preparedResult(
        paneContentID,
        state: .running,
        requestedPaneContentID: request.paneContentID
      )
    case .prepared(let paneContentID, let state):
      prepareResult = preparedResult(
        paneContentID,
        state: state,
        requestedPaneContentID: request.paneContentID
      )
    case .failed(let failure):
      let failureCode =
        failure.paneContentID == request.paneContentID
        ? failure.code
        : TerminalRuntimeFailureCode.terminalHandleMismatch
      prepareResult = TerminalPrepareResult(
        handleID: request.paneContentID,
        paneContentID: request.paneContentID,
        state: .failed,
        failureCode: failureCode
      )
    }

    entries[request.paneContentID] = Entry(
      paneContentID: request.paneContentID,
      state: prepareResult.state,
      workspaceTabID: request.workspaceTabID,
      requestedCWD: request.requestedCWD,
      failureCode: prepareResult.failureCode,
      prepareResult: prepareResult,
      metadataSnapshot: metadataSnapshot
    )
    record("terminal.lifecycle.prepare", paneContentID: request.paneContentID)
    recordSurfaceLifecycle(for: request.paneContentID)
    return prepareResult
  }

  public func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    let result = prepareLocalTerminal(request)

    if let failureCode = result.failureCode {
      return .failed(.init(code: failureCode, paneContentID: result.paneContentID))
    }

    switch result.state {
    case .running:
      return .running(result.handleID)
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize:
      return .prepared(result.handleID, state: result.state)
    case .closing, .destroyed, .failed:
      return .failed(
        .init(code: .terminalRuntimeUnavailable, paneContentID: result.paneContentID)
      )
    }
  }

  public func prepareSSHTerminal(
    _ request: SSHTerminalPreparationRequest
  ) -> TerminalPrepareResult {
    if let entry = entries[request.paneContentID], entry.state != .destroyed {
      return entry.prepareResult
    }

    if let serverAdapter = adapter as? GhosttyTerminalRuntimeAdapter,
      !serverAdapter.serverConnection.isLocal
    {
      // Even discarding an SSHOwnedConnection runs the viewer's ssh executable.
      let result = TerminalPrepareResult(
        handleID: request.paneContentID, paneContentID: request.paneContentID,
        state: .failed, failureCode: .terminalRuntimeUnavailable)
      entries[request.paneContentID] = Entry(
        paneContentID: request.paneContentID, state: .failed, workspaceTabID: request.workspaceTabID,
        failureCode: .terminalRuntimeUnavailable, prepareResult: result, isSSH: true)
      return result
    }

    entries[request.paneContentID] = Entry(
      paneContentID: request.paneContentID,
      state: .recorded,
      workspaceTabID: request.workspaceTabID,
      isSSH: true
    )
    endSSHProcessRemoteCapability(for: request.paneContentID)
    let processSnapshot = sshProcessLifecycleStore.beginGeneration(for: request.paneContentID)
    let ownedConnection: SSHOwnedConnection?
    do {
      if case .profile = request.launchIdentity {
        ownedConnection = try SSHOwnedConnection(base: request.argv)
      } else {
        ownedConnection = nil
      }
    } catch {
      sshProcessLifecycleStore.apply(
        .launchFailed(.factorySetupFailed), paneContentID: request.paneContentID,
        generation: processSnapshot.generation)
      let result = TerminalPrepareResult(
        handleID: request.paneContentID, paneContentID: request.paneContentID,
        state: .failed, failureCode: .terminalRuntimeUnavailable)
      entries[request.paneContentID]?.state = .failed
      entries[request.paneContentID]?.prepareResult = result
      return result
    }
    let channel = SSHRemoteCWDChannel()
    let binding = SSHRemoteCWDProcessBinding(
      processGeneration: processSnapshot.generation,
      channel: channel,
      launchIdentity: request.launchIdentity,
      capabilityEnvironment: SSHTerminalLaunchRequest.environmentWithoutRemoteCWDChannel(
        request.environment
      ),
      ownedConnection: ownedConnection
    )
    sshRemoteCWDBindings[request.paneContentID] = binding
    beginSSHStartupProgress(for: request.paneContentID, binding: binding)
    let generationRequest = SSHTerminalLaunchRequest(
      preparation: request,
      generation: processSnapshot.generation,
      remoteCWDChannel: channel,
      ownedConnection: ownedConnection,
      helperDigests: sshRemoteCapabilityRuntime?.bundledHelperDigests ?? []
    )

    let adapterResult =
      (adapter as? SSHTerminalRuntimeAdapter)?.prepareSSHTerminal(generationRequest)
      ?? .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: request.paneContentID
        ))
    let prepareResult: TerminalPrepareResult

    switch adapterResult {
    case .running(let paneContentID):
      prepareResult = preparedResult(
        paneContentID,
        state: .running,
        requestedPaneContentID: request.paneContentID
      )
    case .prepared(let paneContentID, let state):
      prepareResult = preparedResult(
        paneContentID,
        state: state,
        requestedPaneContentID: request.paneContentID
      )
    case .failed(let failure):
      let failureCode =
        failure.paneContentID == request.paneContentID
        ? failure.code
        : TerminalRuntimeFailureCode.terminalHandleMismatch
      prepareResult = TerminalPrepareResult(
        handleID: request.paneContentID,
        paneContentID: request.paneContentID,
        state: .failed,
        failureCode: failureCode
      )
    }

    if var entry = entries[request.paneContentID] {
      entry.state = prepareResult.state
      entry.failureCode = prepareResult.failureCode
      entry.prepareResult = prepareResult
      entries[request.paneContentID] = entry
    }

    if prepareResult.state == .failed {
      endSSHProcessRemoteCapability(for: request.paneContentID)
      sshProcessLifecycleStore.apply(
        .launchFailed(.runtimeUnavailable),
        paneContentID: request.paneContentID,
        generation: processSnapshot.generation
      )
    } else if let acceptedProcess = sshProcessLifecycleStore.snapshot(
      for: request.paneContentID
    ), acceptedProcess.state == .launching || acceptedProcess.state == .running {
      startSSHRemoteCapability(for: request.paneContentID, binding: binding)
    }
    recordSurfaceLifecycle(for: request.paneContentID)

    return prepareResult
  }

  public func hostView(for paneContentID: PaneContentID) -> NSView {
    guard let entry = entries[paneContentID] else {
      record("terminal.lifecycle.host_view_stale", paneContentID: paneContentID, state: .destroyed)
      return makeRetiredHostView(for: paneContentID)
    }

    if entry.state == .destroyed {
      return retiredHostView(for: paneContentID)
    }

    if let hostView = hostViews[paneContentID] {
      return hostView
    }

    let hostView = adapter.hostView(for: paneContentID)
    hostViews[paneContentID] = hostView
    return hostView
  }

  @discardableResult
  public func focus(
    _ paneContentID: PaneContentID,
    intendedWindowID: String? = nil,
    recordsLifecycleDiagnostics: Bool = true
  ) -> Bool {
    guard isLive(paneContentID) else {
      // Managed SSH panes are focused before their asynchronous preparation records an entry.
      // Keep the intent so hostDidAttach can realize it once the terminal host is installed.
      if entries[paneContentID] == nil, adapter is TerminalFocusRealizingAdapter {
        pendingFocusIntent = PendingFocusIntent(
          paneContentID: paneContentID,
          intendedWindowID: intendedWindowID,
          yieldsToTextInput: true
        )
      }
      return false
    }

    guard let focusAdapter = adapter as? TerminalFocusRealizingAdapter else {
      pendingFocusIntent = nil
      if focusedPaneContentID == paneContentID {
        paneFocusedHandler?(paneContentID)
        return true
      }
      blurFocusedPaneContent(replacingWith: paneContentID)
      isApplyingProgrammaticFocus = true
      defer { isApplyingProgrammaticFocus = false }
      adapter.focus(paneContentID)
      focusedPaneContentID = paneContentID
      if recordsLifecycleDiagnostics {
        record("terminal.lifecycle.focus", paneContentID: paneContentID)
      }
      paneFocusedHandler?(paneContentID)
      return true
    }

    let target = hostView(for: paneContentID)
    guard let window = target.window else {
      if focusedPaneContentID == paneContentID {
        focusedPaneContentID = nil
      }
      pendingFocusIntent = PendingFocusIntent(
        paneContentID: paneContentID,
        intendedWindowID: intendedWindowID
      )
      return false
    }
    guard matches(window, intendedWindowID: intendedWindowID) else {
      pendingFocusIntent = nil
      return false
    }
    if focusedPaneContentID == paneContentID,
      Self.firstResponder(window.firstResponder, represents: target)
    {
      pendingFocusIntent = nil
      paneFocusedHandler?(paneContentID)
      return true
    }

    blurFocusedPaneContent(replacingWith: paneContentID)
    isApplyingProgrammaticFocus = true
    defer { isApplyingProgrammaticFocus = false }
    guard focusAdapter.realizeFocus(paneContentID),
      target.window === window,
      Self.firstResponder(window.firstResponder, represents: target)
    else {
      if focusedPaneContentID == paneContentID {
        focusedPaneContentID = nil
      }
      pendingFocusIntent = nil
      return false
    }
    pendingFocusIntent = nil
    focusedPaneContentID = paneContentID
    if recordsLifecycleDiagnostics {
      record("terminal.lifecycle.focus", paneContentID: paneContentID)
    }
    paneFocusedHandler?(paneContentID)
    return true
  }

  public func hostDidAttach(_ paneContentID: PaneContentID) {
    guard let intent = pendingFocusIntent,
      intent.paneContentID == paneContentID,
      let hostView = hostViews[paneContentID],
      let window = hostView.window,
      matches(window, intendedWindowID: intent.intendedWindowID)
    else {
      return
    }
    // A text field the user moved to while the connection prepared keeps the keyboard.
    if intent.yieldsToTextInput, window.firstResponder is NSText {
      pendingFocusIntent = nil
      return
    }
    guard focus(paneContentID, intendedWindowID: intent.intendedWindowID) else {
      return
    }
    focusRealizedHandler?(paneContentID, String(window.windowNumber))
  }

  public func cancelPendingFocus() {
    pendingFocusIntent = nil
  }

  public func presentActive(_ paneContentID: PaneContentID) {
    guard pendingFocusIntent?.paneContentID != paneContentID else {
      return
    }
    focus(paneContentID)
  }

  public func blur(_ paneContentID: PaneContentID) {
    guard focusedPaneContentID == paneContentID else {
      return
    }

    blurFocusedPaneContent(paneContentID)
  }

  public func presentInactive(_ paneContentID: PaneContentID) {
    guard isLive(paneContentID) else {
      return
    }
    guard focusedPaneContentID != paneContentID else {
      blurFocusedPaneContent(paneContentID)
      return
    }

    adapter.blur(paneContentID)
    record("terminal.lifecycle.blur", paneContentID: paneContentID)
  }

  public func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    guard isLive(paneContentID) else {
      return
    }

    adapter.resize(paneContentID, to: size, scale: scale)
    record("terminal.lifecycle.resize", paneContentID: paneContentID)
  }

  public func pasteText(
    _ text: String,
    to paneContentID: PaneContentID
  ) -> TerminalPasteDeliveryResult {
    pasteText(text, to: paneContentID, binding: { $0.pasteFromClipboard(to: paneContentID) })
  }

  /// A timeout can warn while delivery is still pending on the current stream.
  public func pasteText(
    _ text: String, to paneContentID: PaneContentID,
    onTimeout: @escaping @MainActor () -> Void = {},
    acknowledge: @escaping @MainActor (TerminalPasteDeliveryResult) -> Void
  ) -> TerminalPasteDeliveryResult? {
    guard entries[paneContentID]?.state == .running,
      let adapter = adapter as? TerminalAcknowledgedClipboardPasteDeliveringAdapter
    else {
      return pasteText(text, to: paneContentID)
    }
    guard adapter.canAcknowledgeClipboardPaste(to: paneContentID) else {
      return .unavailable(paneContentID, reason: "Terminal cannot acknowledge the paste right now.",
        diagnosticCode: "terminal_paste_ack_unavailable")
    }

    let result = pasteText(text, to: paneContentID) { _ in
      adapter.pasteFromClipboard(to: paneContentID, onTimeout: onTimeout) { result in
        let code: ComposerSendDiagnosticCode
        switch result {
        case .delivered:
          acknowledge(.delivered(paneContentID))
          return
        case .outcomeUnknown: code = .terminalPasteOutcomeUnknown
        case .tooLarge: code = .terminalPasteTooLarge
        }
        acknowledge(.failed(
          paneContentID, message: code.pasteFailureMessage, diagnosticCode: code.rawValue))
      }
    }
    return result.didDeliver ? nil : result
  }

  private func pasteText(
    _ text: String, to paneContentID: PaneContentID, binding: (TerminalClipboardPasteDeliveringAdapter) -> Bool
  ) -> TerminalPasteDeliveryResult {
    guard entries[paneContentID]?.state == .running else {
      return .unavailable(
        paneContentID,
        reason: "Terminal is not running.",
        diagnosticCode: "terminal_paste_not_running"
      )
    }

    guard let adapter = adapter as? TerminalClipboardPasteDeliveringAdapter else {
      return .unavailable(
        paneContentID,
        reason: "Terminal runtime does not support clipboard paste.",
        diagnosticCode: "terminal_paste_unsupported"
      )
    }

    guard let snapshot = pasteboard.snapshot() else {
      return .failed(
        paneContentID,
        message: "Could not snapshot the pasteboard.",
        diagnosticCode: "terminal_pasteboard_snapshot_failed"
      )
    }

    guard pasteboard.canRestore(snapshot) else {
      return .failed(
        paneContentID,
        message: "Could not restore the pasteboard.",
        diagnosticCode: "terminal_pasteboard_restore_failed"
      )
    }

    guard pasteboard.writeString(text) else {
      guard pasteboard.restore(snapshot) else {
        return .failed(
          paneContentID,
          message: "Could not restore the pasteboard.",
          diagnosticCode: "terminal_pasteboard_restore_failed"
        )
      }
      return .failed(
        paneContentID,
        message: "Could not write text to the pasteboard.",
        diagnosticCode: "terminal_pasteboard_write_failed"
      )
    }

    let didPaste = binding(adapter)
    let didRestore = pasteboard.restore(snapshot)

    guard didRestore else {
      let message = "Could not restore the pasteboard."
      let code = "terminal_pasteboard_restore_failed"
      if didPaste {
        record(
          "terminal.paste.restore_failed", paneContentID: paneContentID, state: .running,
          metadataAttributes: ["diagnostic.code": code])
        return .deliveredWithPasteboardRestoreFailure(paneContentID, message: message, diagnosticCode: code)
      }
      return .failed(paneContentID, message: message, diagnosticCode: code)
    }

    guard didPaste else {
      return .failed(
        paneContentID,
        message: "Terminal paste binding failed.",
        diagnosticCode: "terminal_paste_binding_failed"
      )
    }

    return .delivered(paneContentID)
  }

  public func sendKey(
    _ key: InputKeyStroke,
    to paneContentID: PaneContentID
  ) -> TerminalKeyDeliveryResult {
    guard let entry = entries[paneContentID] else {
      return .unavailable(
        paneContentID,
        reason: "Terminal pane is unavailable.",
        diagnosticCode: "terminal_key_pane_unavailable"
      )
    }

    guard entry.state == .running else {
      return .unavailable(
        paneContentID,
        reason: "Terminal is not running.",
        diagnosticCode: "terminal_key_not_running"
      )
    }

    guard let adapter = adapter as? TerminalKeyInputDeliveringAdapter else {
      return .unavailable(
        paneContentID,
        reason: "Terminal runtime does not support key delivery.",
        diagnosticCode: "terminal_key_delivery_unsupported"
      )
    }

    return adapter.sendKey(key, to: paneContentID)
  }

  public func keyAvailability(
    _ key: InputKeyStroke,
    to paneContentID: PaneContentID
  ) -> TerminalKeyDeliveryResult {
    guard let entry = entries[paneContentID] else {
      return .unavailable(
        paneContentID,
        reason: "Terminal pane is unavailable.",
        diagnosticCode: "terminal_key_pane_unavailable"
      )
    }

    guard entry.state == .running else {
      return .unavailable(
        paneContentID,
        reason: "Terminal is not running.",
        diagnosticCode: "terminal_key_not_running"
      )
    }

    guard adapter is TerminalKeyInputDeliveringAdapter else {
      return .unavailable(
        paneContentID,
        reason: "Terminal runtime does not support key delivery.",
        diagnosticCode: "terminal_key_delivery_unsupported"
      )
    }

    return TerminalKeyInputDelivery.availability(key, to: paneContentID)
  }

  public func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    guard isLive(paneContentID) else {
      let result = TerminalConfigReloadResult.skipped(
        paneContentID,
        reason: "terminal_not_running"
      )
      recordReload(configuration, paneContentID: paneContentID, source: source, result: result)
      return result
    }
    guard let adapter = adapter as? TerminalRuntimeConfigurationReloadingAdapter else {
      let result = TerminalConfigReloadResult.failed(
        TerminalConfigReloadFailure(
          paneContentID: paneContentID,
          diagnosticCode: "terminal_config_reload_unsupported",
          message: "Terminal runtime does not support config reload."
        ))
      recordReload(configuration, paneContentID: paneContentID, source: source, result: result)
      return result
    }
    let result = adapter.reloadConfiguration(configuration, for: paneContentID, source: source)
    recordReload(configuration, paneContentID: paneContentID, source: source, result: result)
    return result
  }

  internal func preparedResult(
    _ adapterPaneContentID: PaneContentID,
    state: TerminalRuntimeState,
    requestedPaneContentID: PaneContentID
  ) -> TerminalPrepareResult {
    guard adapterPaneContentID == requestedPaneContentID else {
      return TerminalPrepareResult(
        handleID: requestedPaneContentID,
        paneContentID: requestedPaneContentID,
        state: .failed,
        failureCode: .terminalHandleMismatch
      )
    }

    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      return TerminalPrepareResult(
        handleID: requestedPaneContentID,
        paneContentID: requestedPaneContentID,
        state: state
      )
    case .closing, .destroyed, .failed:
      return TerminalPrepareResult(
        handleID: requestedPaneContentID,
        paneContentID: requestedPaneContentID,
        state: .failed,
        failureCode: .terminalRuntimeUnavailable
      )
    }
  }

  internal func normalize(
    _ result: TerminalClosePolicyResult,
    for paneContentID: PaneContentID
  ) -> TerminalClosePolicyResult {
    switch result {
    case .closed:
      .closed(paneContentID)
    case .notRunning:
      .notRunning(paneContentID)
    case .requiresConfirmation(let prompt):
      .requiresConfirmation(prompt)
    case .failed(let failure):
      .failed(
        .init(
          code: failure.paneContentID == paneContentID ? failure.code : .terminalHandleMismatch,
          paneContentID: paneContentID
        )
      )
    }
  }

  internal func lifecycleEntryState(
    _ state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode?
  ) -> (state: TerminalRuntimeState, failureCode: TerminalRuntimeFailureCode?)? {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      (state, nil)
    case .failed:
      (.failed, failureCode ?? .terminalRuntimeUnavailable)
    case .closing, .destroyed:
      nil
    }
  }

  internal func retiredHostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }

    let hostView = makeRetiredHostView(for: paneContentID)
    hostViews[paneContentID] = hostView
    return hostView
  }

  internal func makeRetiredHostView(for paneContentID: PaneContentID) -> NSView {
    let hostView = NSView()
    hostView.setAccessibilityIdentifier("ibudo-terminal-retired-\(paneContentID.rawValue)")
    return hostView
  }
}
