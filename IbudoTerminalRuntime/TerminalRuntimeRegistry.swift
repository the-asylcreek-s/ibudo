import AppKit
import IbudoCore

private struct PendingFocusIntent {
  let paneContentID: PaneContentID
  let intendedWindowID: String?
}

@MainActor
public final class TerminalRuntimeRegistry {
  private let adapter: TerminalRuntimeAdapter
  private let pasteboard: TerminalPasteboard
  private let traceRecorder: TerminalRuntimeTraceRecorder?
  private let sshProcessLifecycleStore = SSHProcessLifecycleStore()
  private var entries: [PaneContentID: Entry] = [:]
  private var hostViews: [PaneContentID: NSView] = [:]
  private var focusedPaneContentID: PaneContentID?
  private var pendingFocusIntent: PendingFocusIntent?
  private weak var mainWindow: NSWindow?
  private var focusRealizedHandler: (@MainActor (PaneContentID, String) -> Void)?
  private var observedFocusHandler: (@MainActor (PaneContentID) -> Void)?
  private var metadataHandler: TerminalMetadataHandler?
  private var sshProcessTransitionHandler: SSHProcessTransitionHandler?
  private var isApplyingProgrammaticFocus = false

  public init(
    adapter: TerminalRuntimeAdapter,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil
  ) {
    self.adapter = adapter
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

  public init(
    adapter: TerminalRuntimeAdapter,
    pasteboard: TerminalPasteboard,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil
  ) {
    self.adapter = adapter
    self.pasteboard = pasteboard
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

  private func bindSSHProcessEvidenceHandler() {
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

  private func bindSSHProcessLifecycleStore() {
    sshProcessLifecycleStore.transitionHandler = { [weak self] paneContentID, snapshot in
      self?.recordSSHProcessTransition(paneContentID, snapshot: snapshot)
      self?.sshProcessTransitionHandler?(paneContentID, snapshot)
    }
  }

  public func bindObservedFocusHandler(
    _ handler: (@MainActor (PaneContentID) -> Void)?
  ) {
    observedFocusHandler = handler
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

    entries[request.paneContentID] = Entry(
      paneContentID: request.paneContentID,
      state: .recorded,
      workspaceTabID: request.workspaceTabID,
      isSSH: true
    )
    let processSnapshot = sshProcessLifecycleStore.beginGeneration(for: request.paneContentID)
    let generationRequest = SSHTerminalLaunchRequest(
      preparation: request,
      generation: processSnapshot.generation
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
      sshProcessLifecycleStore.apply(
        .launchFailed(.runtimeUnavailable),
        paneContentID: request.paneContentID,
        generation: processSnapshot.generation
      )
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
    intendedWindowID: String? = nil
  ) -> Bool {
    guard isLive(paneContentID) else {
      return false
    }

    guard let focusAdapter = adapter as? TerminalFocusRealizingAdapter else {
      pendingFocusIntent = nil
      if focusedPaneContentID == paneContentID {
        return true
      }
      blurFocusedPaneContent(replacingWith: paneContentID)
      isApplyingProgrammaticFocus = true
      defer { isApplyingProgrammaticFocus = false }
      adapter.focus(paneContentID)
      focusedPaneContentID = paneContentID
      record("terminal.lifecycle.focus", paneContentID: paneContentID)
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
    record("terminal.lifecycle.focus", paneContentID: paneContentID)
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

    let didPaste = adapter.pasteFromClipboard(to: paneContentID)
    let didRestore = pasteboard.restore(snapshot)

    guard didRestore else {
      return .failed(
        paneContentID,
        message: "Could not restore the pasteboard.",
        diagnosticCode: "terminal_pasteboard_restore_failed"
      )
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

  public func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard var entry = entries[paneContentID], entry.canClose else {
      return entries[paneContentID]?.closeResult ?? .notRunning(paneContentID)
    }
    guard !entry.isSSH else {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: paneContentID
        )
      )
    }

    let effectiveReason: TerminalCloseReason
    switch reason {
    case .userConfirmed(let confirmationID):
      guard let prompt = entry.pendingConfirmationPrompt else {
        effectiveReason = .userRequested
        break
      }
      guard prompt.id == confirmationID else {
        record("terminal.lifecycle.close", paneContentID: paneContentID)
        return .requiresConfirmation(prompt)
      }
      effectiveReason = reason
    case .userRequested, .paneDestroyed, .runtimeFailed:
      effectiveReason = reason
    }

    let result = normalize(
      adapter.close(paneContentID, reason: effectiveReason), for: paneContentID)
    switch result {
    case .closed, .notRunning:
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      entry.stateBeforeClose = entry.state
      entry.state = .closing
      entry.closeResult = result
      entry.pendingConfirmationPromptBeforeClose = entry.pendingConfirmationPrompt
      entry.pendingConfirmationPrompt = nil
    case .failed(let failure):
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      entry.state = .failed
      entry.failureCode = failure.code
      entry.closeResult = result
      entry.pendingConfirmationPrompt = nil
      entry.pendingConfirmationPromptBeforeClose = nil
      hostViews[paneContentID] = nil
    case .requiresConfirmation(let prompt):
      entry.pendingConfirmationPrompt = prompt
      entry.pendingConfirmationPromptBeforeClose = nil
      entries[paneContentID] = entry
      record("terminal.lifecycle.close", paneContentID: paneContentID)
      return result
    }
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: entry.state,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.close", paneContentID: paneContentID)
    return result
  }

  public func preflightUserClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    guard var entry = entries[paneContentID] else {
      return .notRunning(paneContentID)
    }
    guard entry.canClose else {
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return entry.closeResult ?? .notRunning(paneContentID)
    }
    guard let adapter = adapter as? TerminalClosePreflightingAdapter else {
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: paneContentID
        )
      )
    }

    let currentIdentity = userClosePreflightIdentity(for: paneContentID, entry: entry)
    if entry.userClosePreflightAccepted {
      if entry.userClosePreflightWasConfirmed,
        entry.userClosePreflightIdentity == currentIdentity
      {
        return .closed(paneContentID)
      }
      entry.resetUserClosePreflight()
    }
    if case .userConfirmed(let confirmationID) = reason {
      guard let pendingPrompt = entry.pendingConfirmationPrompt else {
        entry.resetUserClosePreflight()
        entries[paneContentID] = entry
        return .failed(
          TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
        )
      }
      guard pendingPrompt.id == confirmationID else {
        return .requiresConfirmation(pendingPrompt)
      }
      guard entry.userClosePreflightIdentity == currentIdentity else {
        entry.resetUserClosePreflight()
        entries[paneContentID] = entry
        return .failed(
          TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
        )
      }
    }

    let preflightIdentity = userClosePreflightIdentity(for: paneContentID, entry: entry)
    let result = normalize(adapter.preflightClose(paneContentID, reason: reason), for: paneContentID)
    let latestEntry = entries[paneContentID] ?? entry
    guard preflightIdentity == userClosePreflightIdentity(for: paneContentID, entry: latestEntry)
    else {
      entry = latestEntry
      entry.resetUserClosePreflight()
      entries[paneContentID] = entry
      return .failed(
        TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneContentID)
      )
    }
    entry = latestEntry
    switch result {
    case .closed, .notRunning:
      entry.userClosePreflightAccepted = true
      if case .userConfirmed = reason {
        entry.userClosePreflightWasConfirmed = true
      } else {
        entry.userClosePreflightWasConfirmed = false
      }
      entry.pendingConfirmationPrompt = nil
      entry.userClosePreflightIdentity = preflightIdentity
    case .requiresConfirmation(let prompt):
      entry.pendingConfirmationPrompt = prompt
      entry.userClosePreflightAccepted = false
      entry.userClosePreflightWasConfirmed = false
      entry.userClosePreflightIdentity = preflightIdentity
    case .failed:
      entry.resetUserClosePreflight()
    }
    entries[paneContentID] = entry
    return result
  }

  @discardableResult
  public func commitUserClose(_ paneContentID: PaneContentID) -> Bool {
    guard var entry = entries[paneContentID], entry.userClosePreflightAccepted,
      entry.userClosePreflightIdentity == userClosePreflightIdentity(for: paneContentID, entry: entry)
    else {
      resetUserClosePreflight(paneContentID)
      return false
    }

    if let snapshot = sshProcessLifecycleStore.snapshot(for: paneContentID) {
      _ = sshProcessLifecycleStore.cancel(
        paneContentID: paneContentID,
        generation: snapshot.generation
      )
    }
    (adapter as? TerminalChildTerminatingAdapter)?.terminateChild(paneContentID)
    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    entry.stateBeforeClose = entry.state
    entry.state = .closing
    entry.closeResult = .closed(paneContentID)
    entry.pendingConfirmationPrompt = nil
    entry.userClosePreflightAccepted = false
    entry.userClosePreflightWasConfirmed = false
    entry.userClosePreflightIdentity = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: .closing,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    return true
  }

  public func resetUserClosePreflight(_ paneContentID: PaneContentID) {
    guard var entry = entries[paneContentID] else {
      return
    }
    entry.resetUserClosePreflight()
    entries[paneContentID] = entry
  }

  private func userClosePreflightIdentity(
    for paneContentID: PaneContentID,
    entry: Entry
  ) -> UserClosePreflightIdentity {
    let processSnapshot = entry.isSSH ? sshProcessLifecycleStore.snapshot(for: paneContentID) : nil
    return UserClosePreflightIdentity(
      runtimeState: entry.state,
      sshGeneration: processSnapshot?.generation,
      sshProcessState: processSnapshot?.state
    )
  }

  public func pendingUserCloseConfirmationID(
    for paneContentID: PaneContentID
  ) -> ActionConfirmationID? {
    entries[paneContentID]?.pendingConfirmationPrompt?.id
  }

  public func cancelClose(_ paneContentID: PaneContentID) {
    guard var entry = entries[paneContentID],
      entry.state == .closing,
      let stateBeforeClose = entry.stateBeforeClose
    else {
      return
    }

    (adapter as? TerminalCloseCancellationAdapter)?.cancelClose(paneContentID)
    entry.state = stateBeforeClose
    entry.closeResult = nil
    entry.stateBeforeClose = nil
    entry.pendingConfirmationPrompt = entry.pendingConfirmationPromptBeforeClose
    entry.pendingConfirmationPromptBeforeClose = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: stateBeforeClose,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.close_cancelled", paneContentID: paneContentID)
  }

  public func destroy(_ paneContentID: PaneContentID) {
    if entries[paneContentID]?.state == .destroyed {
      return
    }

    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    adapter.destroy(paneContentID)
    hostViews[paneContentID] = makeRetiredHostView(for: paneContentID)
    var entry = entries[paneContentID] ?? Entry(paneContentID: paneContentID, state: .destroyed)
    entry.state = .destroyed
    entry.closeResult = nil
    entry.pendingConfirmationPrompt = nil
    entry.pendingConfirmationPromptBeforeClose = nil
    entry.userClosePreflightIdentity = nil
    entry.userClosePreflightAccepted = false
    entry.userClosePreflightWasConfirmed = false
    entry.stateBeforeClose = nil
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: .destroyed,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.destroy", paneContentID: paneContentID)
  }

  public func processExited(
    _ paneContentID: PaneContentID,
    status: TerminalProcessExitStatus
  ) {
    processExited(paneContentID, report: .statusOnly(status))
  }

  public func processExited(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) {
    guard var entry = entries[paneContentID] else {
      record(
        "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: .destroyed)
      return
    }

    guard entry.state != .destroyed else {
      record(
        "terminal.lifecycle.process_exit_stale", paneContentID: paneContentID, state: entry.state)
      return
    }

    cancelPendingFocus(for: paneContentID)
    blur(paneContentID)
    adapter.destroy(paneContentID)
    hostViews[paneContentID] = makeRetiredHostView(for: paneContentID)
    entry.state = .destroyed
    entry.lastProcessExitSource = report.source
    entry.lastProcessExitStatus = report.status
    entry.lastProcessExitRuntimeDurationNanos = report.runtimeDurationNanos
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: .destroyed,
      failureCode: entry.failureCode
    )
    entries[paneContentID] = entry
    record("terminal.lifecycle.process_exit", paneContentID: paneContentID)
  }

  public func surfaceLifecycleChanged(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    guard var entry = entries[paneContentID] else {
      record("terminal.lifecycle.surface_stale", paneContentID: paneContentID, state: .destroyed)
      return
    }

    guard entry.state != .destroyed else {
      record("terminal.lifecycle.surface_stale", paneContentID: paneContentID, state: entry.state)
      return
    }

    guard let next = lifecycleEntryState(state, failureCode: failureCode) else {
      return
    }

    if entry.state == next.state && entry.failureCode == next.failureCode {
      return
    }

    if next.state == .failed {
      cancelPendingFocus(for: paneContentID)
      blur(paneContentID)
      hostViews[paneContentID] = nil
    }
    entry.state = next.state
    entry.failureCode = next.failureCode
    entry.prepareResult = TerminalPrepareResult(
      handleID: paneContentID,
      paneContentID: paneContentID,
      state: next.state,
      failureCode: next.failureCode
    )
    entries[paneContentID] = entry
    recordSurfaceLifecycle(for: paneContentID)
  }

  public func isRunning(_ paneContentID: PaneContentID) -> Bool {
    entries[paneContentID]?.state == .running
  }

  public func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let entry = entries[paneContentID] else {
      return adapter.debugSnapshot(for: paneContentID)
    }
    let adapterSnapshot = adapter.debugSnapshot(for: paneContentID)

    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: entry.state,
      adapterState: adapterSnapshot?.state,
      failureCode: entry.failureCode,
      requestedCWD: entry.metadataSnapshot.requestedCWD.isEmpty
        ? adapterSnapshot?.requestedCWD
        : entry.metadataSnapshot.requestedCWD,
      reportedCWD: entry.metadataSnapshot.reportedCWD ?? adapterSnapshot?.reportedCWD,
      effectiveCWD: entry.metadataSnapshot.effectiveCWD.isEmpty
        ? adapterSnapshot?.effectiveCWD
        : entry.metadataSnapshot.effectiveCWD,
      titleMetadata: entry.metadataSnapshot.titleMetadata,
      titleSource: entry.titleSourceOverride ?? entry.metadataSnapshot.titleSource,
      hasUserTitleOverride: entry.hasUserTitleOverride,
      isFocused: focusedPaneContentID == paneContentID,
      shellIntegrationStatus: entry.metadataSnapshot.shellIntegrationStatus,
      progressMetadata: entry.runtimeMetadataSnapshot.progressMetadata,
      notificationMetadata: entry.runtimeMetadataSnapshot.notificationMetadata,
      lastProcessExitSource: entry.lastProcessExitSource ?? adapterSnapshot?.lastProcessExitSource,
      lastProcessExitStatus: entry.lastProcessExitStatus ?? adapterSnapshot?.lastProcessExitStatus,
      lastProcessExitRuntimeDurationNanos: entry.lastProcessExitRuntimeDurationNanos
        ?? adapterSnapshot?.lastProcessExitRuntimeDurationNanos,
      environmentKeys: adapterSnapshot?.environmentKeys ?? [],
      configFingerprint: adapterSnapshot?.configFingerprint,
      configLayerNames: adapterSnapshot?.configLayerNames ?? [],
      configDiagnostics: adapterSnapshot?.configDiagnostics ?? []
    )
  }

  public func isLive(_ paneContentID: PaneContentID) -> Bool {
    entries[paneContentID]?.isLive == true
  }

  private func bindAdapterObservedFocusHandler() {
    guard let adapter = adapter as? TerminalObservedFocusReportingAdapter else {
      return
    }

    adapter.observedFocusHandler = { [weak self] paneContentID, focused in
      self?.adapterObservedFocusChanged(paneContentID, focused: focused)
    }
  }

  private static func firstResponder(_ responder: NSResponder?, represents target: NSView) -> Bool {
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

  private func matches(_ window: NSWindow, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else {
      return true
    }
    if intendedWindowID == "main-window" {
      return window === mainWindow
    }
    return intendedWindowID == String(window.windowNumber)
  }

  private func cancelPendingFocus(for paneContentID: PaneContentID) {
    if pendingFocusIntent?.paneContentID == paneContentID {
      pendingFocusIntent = nil
    }
  }

  private func bindAdapterMetadataHandler() {
    guard let adapter = adapter as? TerminalMetadataReportingAdapter else {
      return
    }

    adapter.metadataHandler = { [weak self] paneContentID, signal in
      self?.adapterMetadataChanged(paneContentID, signal: signal)
    }
  }

  private func adapterObservedFocusChanged(_ paneContentID: PaneContentID, focused: Bool) {
    guard !isApplyingProgrammaticFocus else {
      return
    }

    guard focused else {
      if focusedPaneContentID == paneContentID {
        focusedPaneContentID = nil
      }
      return
    }

    guard isLive(paneContentID) else {
      return
    }

    guard focusedPaneContentID != paneContentID else {
      return
    }

    focusedPaneContentID = paneContentID
    observedFocusHandler?(paneContentID)
  }

  private func adapterMetadataChanged(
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

  private func applyRegistryOwnedMetadata(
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

  private func blurFocusedPaneContent(replacingWith paneContentID: PaneContentID) {
    guard focusedPaneContentID != paneContentID else {
      return
    }
    guard let focusedPaneContentID else {
      return
    }

    blurFocusedPaneContent(focusedPaneContentID)
  }

  private func blurFocusedPaneContent(_ paneContentID: PaneContentID) {
    focusedPaneContentID = nil
    guard isLive(paneContentID) else {
      return
    }

    adapter.blur(paneContentID)
    record("terminal.lifecycle.blur", paneContentID: paneContentID)
  }

  private func preparedResult(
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

  private func record(_ name: String, paneContentID: PaneContentID) {
    guard let entry = entries[paneContentID] else {
      return
    }

    record(name, entry: entry)
  }

  private func record(
    _ name: String,
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    metadataAttributes: [String: String] = [:]
  ) {
    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: entry?.requestedCWD,
        reportedCWD: entry?.metadataSnapshot.reportedCWD,
        effectiveCWD: entry?.metadataSnapshot.effectiveCWD,
        state: state,
        failureCode: entry?.failureCode,
        metadataAttributes: metadataAttributes
      )
    )
  }

  private func record(
    _ name: String,
    entry: Entry,
    metadataAttributes: [String: String] = [:]
  ) {
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: entry.workspaceTabID,
        paneContentID: entry.paneContentID,
        requestedCWD: entry.requestedCWD,
        reportedCWD: entry.metadataSnapshot.reportedCWD,
        effectiveCWD: entry.metadataSnapshot.effectiveCWD,
        state: entry.state,
        failureCode: entry.failureCode,
        metadataAttributes: metadataAttributes
      )
    )
  }

  private func recordSSHProcessTransition(
    _ paneContentID: PaneContentID,
    snapshot: SSHProcessLifecycleSnapshot
  ) {
    var attributes = [
      "pane_kind": PaneKind.sshTerminal.rawValue,
      "ssh_process_state": snapshot.state.rawValue,
    ]
    if let launchFailureCode = snapshot.launchFailureCode {
      attributes["diagnostic.code"] = launchFailureCode.rawValue
    }
    if let exitDisposition = snapshot.exitDisposition {
      switch exitDisposition {
      case .exitStatus(let code):
        attributes["ssh_exit_disposition"] = "exited"
        attributes["exit_code"] = String(code)
      case .signal(let signal):
        attributes["ssh_exit_disposition"] = "signaled"
        attributes["signal"] = String(signal)
      case .unknown:
        attributes["ssh_exit_disposition"] = "unknown"
      }
    }
    if let runtimeDurationNanos = snapshot.runtimeDurationNanos {
      attributes["runtime_duration_ns"] = String(runtimeDurationNanos)
    }

    let entry = entries[paneContentID]
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.ssh.process_state",
        workspaceTabID: entry?.workspaceTabID,
        paneContentID: paneContentID,
        state: entry?.state ?? .recorded,
        metadataAttributes: attributes
      )
    )
  }

  private func recordReload(
    _ configuration: EffectiveTerminalConfiguration,
    paneContentID: PaneContentID,
    source: TerminalConfigReloadSource,
    result: TerminalConfigReloadResult
  ) {
    guard let entry = entries[paneContentID] else {
      return
    }

    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: "terminal.config.reload",
        workspaceTabID: entry.workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: entry.requestedCWD,
        reportedCWD: entry.metadataSnapshot.reportedCWD,
        effectiveCWD: entry.metadataSnapshot.effectiveCWD,
        state: entry.state,
        failureCode: entry.failureCode,
        configFingerprint: configuration.fingerprint,
        configLayerNames: configuration.layerNames,
        reloadSource: source,
        reloadFailureDiagnosticCode: result.failure?.diagnosticCode
      )
    )
  }

  private func recordSurfaceLifecycle(for paneContentID: PaneContentID) {
    guard let entry = entries[paneContentID],
      let name = surfaceLifecycleTraceName(for: entry.state)
    else {
      return
    }
    record(name, entry: entry)
  }

  private func surfaceLifecycleTraceName(for state: TerminalRuntimeState) -> String? {
    switch state {
    case .pendingSurface, .waitingForWindow, .waitingForSize:
      "terminal.lifecycle.surface_pending"
    case .running:
      "terminal.lifecycle.surface_created"
    case .failed:
      "terminal.lifecycle.surface_failed"
    case .recorded, .closing, .destroyed:
      nil
    }
  }

  private func normalize(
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

  private func lifecycleEntryState(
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

  private func retiredHostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }

    let hostView = makeRetiredHostView(for: paneContentID)
    hostViews[paneContentID] = hostView
    return hostView
  }

  private func makeRetiredHostView(for paneContentID: PaneContentID) -> NSView {
    let hostView = NSView()
    hostView.setAccessibilityIdentifier("ibudo-terminal-retired-\(paneContentID.rawValue)")
    return hostView
  }
}

private struct Entry {
  var paneContentID: PaneContentID
  var state: TerminalRuntimeState
  var workspaceTabID: WorkspaceTabID?
  var requestedCWD: String?
  var failureCode: TerminalRuntimeFailureCode?
  var closeResult: TerminalClosePolicyResult?
  var pendingConfirmationPrompt: ActionConfirmationPrompt?
  var pendingConfirmationPromptBeforeClose: ActionConfirmationPrompt?
  var stateBeforeClose: TerminalRuntimeState?
  var prepareResult: TerminalPrepareResult
  var metadataSnapshot: TerminalMetadataSnapshot
  var runtimeMetadataSnapshot: TerminalRuntimeMetadataSnapshot
  var titleSourceOverride: TerminalTitleSource?
  var hasUserTitleOverride: Bool
  var lastProcessExitSource: TerminalProcessExitReportSource?
  var lastProcessExitStatus: TerminalProcessExitStatus?
  var lastProcessExitRuntimeDurationNanos: UInt64?
  var isSSH: Bool
  var userClosePreflightAccepted: Bool
  var userClosePreflightWasConfirmed: Bool
  var userClosePreflightIdentity: UserClosePreflightIdentity?

  init(
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    workspaceTabID: WorkspaceTabID? = nil,
    requestedCWD: String? = nil,
    failureCode: TerminalRuntimeFailureCode? = nil,
    closeResult: TerminalClosePolicyResult? = nil,
    pendingConfirmationPrompt: ActionConfirmationPrompt? = nil,
    pendingConfirmationPromptBeforeClose: ActionConfirmationPrompt? = nil,
    stateBeforeClose: TerminalRuntimeState? = nil,
    prepareResult: TerminalPrepareResult? = nil,
    metadataSnapshot: TerminalMetadataSnapshot = TerminalMetadataSnapshot(),
    runtimeMetadataSnapshot: TerminalRuntimeMetadataSnapshot = TerminalRuntimeMetadataSnapshot(),
    titleSourceOverride: TerminalTitleSource? = nil,
    hasUserTitleOverride: Bool = false,
    lastProcessExitSource: TerminalProcessExitReportSource? = nil,
    lastProcessExitStatus: TerminalProcessExitStatus? = nil,
    lastProcessExitRuntimeDurationNanos: UInt64? = nil,
    isSSH: Bool = false,
    userClosePreflightAccepted: Bool = false,
    userClosePreflightWasConfirmed: Bool = false,
    userClosePreflightIdentity: UserClosePreflightIdentity? = nil
  ) {
    self.paneContentID = paneContentID
    self.state = state
    self.workspaceTabID = workspaceTabID
    self.requestedCWD = requestedCWD
    self.failureCode = failureCode
    self.closeResult = closeResult
    self.pendingConfirmationPrompt = pendingConfirmationPrompt
    self.pendingConfirmationPromptBeforeClose = pendingConfirmationPromptBeforeClose
    self.stateBeforeClose = stateBeforeClose
    self.metadataSnapshot = metadataSnapshot
    if self.metadataSnapshot.requestedCWD.isEmpty, let requestedCWD {
      self.metadataSnapshot.requestedCWD = requestedCWD
    }
    self.runtimeMetadataSnapshot = runtimeMetadataSnapshot
    self.titleSourceOverride = titleSourceOverride
    self.hasUserTitleOverride = hasUserTitleOverride
    self.lastProcessExitSource = lastProcessExitSource
    self.lastProcessExitStatus = lastProcessExitStatus
    self.lastProcessExitRuntimeDurationNanos = lastProcessExitRuntimeDurationNanos
    self.isSSH = isSSH
    self.userClosePreflightAccepted = userClosePreflightAccepted
    self.userClosePreflightWasConfirmed = userClosePreflightWasConfirmed
    self.userClosePreflightIdentity = userClosePreflightIdentity
    self.prepareResult =
      prepareResult
      ?? TerminalPrepareResult(
        handleID: paneContentID,
        paneContentID: paneContentID,
        state: state,
        failureCode: failureCode
      )
  }

  var isLive: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      true
    case .closing, .destroyed, .failed:
      false
    }
  }

  var canClose: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      true
    case .closing, .destroyed, .failed:
      false
    }
  }

  mutating func resetUserClosePreflight() {
    pendingConfirmationPrompt = nil
    userClosePreflightAccepted = false
    userClosePreflightWasConfirmed = false
    userClosePreflightIdentity = nil
  }
}

private struct UserClosePreflightIdentity: Equatable {
  let runtimeState: TerminalRuntimeState
  let sshGeneration: SSHProcessGeneration?
  let sshProcessState: SSHProcessState?
}

@MainActor
final class AppKitTerminalPasteboard: TerminalPasteboard {
  private let pasteboard: NSPasteboard
  private let itemFactory: () -> NSPasteboardItem

  init(
    pasteboard: NSPasteboard = .general,
    itemFactory: @escaping () -> NSPasteboardItem = { NSPasteboardItem() }
  ) {
    self.pasteboard = pasteboard
    self.itemFactory = itemFactory
  }

  func snapshot() -> TerminalPasteboardSnapshot? {
    let itemSnapshots = pasteboard.pasteboardItems?.map(TerminalPasteboardItemSnapshot.snapshot)
    guard itemSnapshots?.contains(nil) != true else {
      return nil
    }

    return TerminalPasteboardSnapshot(
      string: pasteboard.string(forType: .string),
      items: itemSnapshots?.compactMap(\.self) ?? []
    )
  }

  func writeString(_ string: String) -> Bool {
    pasteboard.clearContents()
    return pasteboard.setString(string, forType: .string)
  }

  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    guard !snapshot.items.isEmpty else {
      return true
    }

    for snapshotItem in snapshot.items {
      let item = itemFactory()
      guard snapshotItem.restore(to: item) else {
        return false
      }
    }
    return true
  }

  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    guard !snapshot.items.isEmpty else {
      guard let string = snapshot.string else {
        pasteboard.clearContents()
        return true
      }
      pasteboard.clearContents()
      return pasteboard.setString(string, forType: .string)
    }

    var items: [NSPasteboardItem] = []
    for snapshotItem in snapshot.items {
      let item = itemFactory()
      guard snapshotItem.restore(to: item) else {
        return false
      }
      items.append(item)
    }

    pasteboard.clearContents()
    return pasteboard.writeObjects(items)
  }
}

extension NSPasteboardItem: TerminalPasteboardItemReading, TerminalPasteboardItemWriting {
  var pasteboardTypeNames: [String] {
    types.map(\.rawValue)
  }

  func data(forTypeName typeName: String) -> Data? {
    data(forType: NSPasteboard.PasteboardType(typeName))
  }

  func setData(_ data: Data, forTypeName typeName: String) -> Bool {
    setData(data, forType: NSPasteboard.PasteboardType(typeName))
  }
}
