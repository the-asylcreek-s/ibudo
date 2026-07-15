import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

private struct FocusRestorationResult {
  let succeeded: Bool
  let restoredOwner: FocusTransitionOwner
  let restoredPaneID: PaneContentID?
  let diagnosticCode: String?
}

@MainActor
public final class FocusTransitionCoordinator {
  public typealias PaneFocusDispatcher =
    @MainActor (PaneContentID, ActionContextSnapshot) -> ActionDispatchResult
  public typealias TerminalRuntimeFocusedPaneIDProvider = @MainActor () -> PaneContentID?
  public typealias RestoreStarted = @MainActor (FocusSnapshot, FocusTransitionReason) -> Void
  public typealias FocusPresentationUpdater =
    @MainActor (PaneContentID?, ActionContextSnapshot) -> Void
  public typealias PaneFocusRealizationProvider =
    @MainActor (PaneContentID, ActionContextSnapshot) -> Bool

  private let dispatchPaneFocus: PaneFocusDispatcher
  private let terminalRuntimeFocusedPaneID: TerminalRuntimeFocusedPaneIDProvider
  private let isCommandPaletteOpen: @MainActor () -> Bool
  private let isComposerFocused: @MainActor () -> Bool
  private let traceRecorder: FocusTransitionTraceRecorder?
  private let restoreStarted: RestoreStarted
  private let focusPresentationUpdater: FocusPresentationUpdater
  private let isPaneFocusRealized: PaneFocusRealizationProvider
  private let cancelPendingPaneFocus: @MainActor () -> Void
  private var focusRevision = 0
  private var pendingPaneFocus: PendingPaneFocus?
  private weak var mainWindow: NSWindow?
  private var nextRestorationID = 0
  private var activeRestorations: [Int: FocusRestorationState] = [:]

  public init(
    dispatchPaneFocus: @escaping PaneFocusDispatcher = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Pane focus dispatch unavailable",
          diagnosticCode: "pane_focus_dispatch_unavailable"
        )
      )
    },
    requestComposerFocus _: @escaping @MainActor () -> Bool = { false },
    terminalRuntimeFocusedPaneID: @escaping TerminalRuntimeFocusedPaneIDProvider = { nil },
    isCommandPaletteOpen: @escaping @MainActor () -> Bool = { false },
    isComposerFocused: @escaping @MainActor () -> Bool = { false },
    traceRecorder: FocusTransitionTraceRecorder? = nil,
    restoreStarted: @escaping RestoreStarted = { _, _ in },
    focusPresentationUpdater: @escaping FocusPresentationUpdater = { _, _ in },
    isPaneFocusRealized: @escaping PaneFocusRealizationProvider = { _, _ in true },
    cancelPendingPaneFocus: @escaping @MainActor () -> Void = {}
  ) {
    self.dispatchPaneFocus = dispatchPaneFocus
    self.terminalRuntimeFocusedPaneID = terminalRuntimeFocusedPaneID
    self.isCommandPaletteOpen = isCommandPaletteOpen
    self.isComposerFocused = isComposerFocused
    self.traceRecorder = traceRecorder
    self.restoreStarted = restoreStarted
    self.focusPresentationUpdater = focusPresentationUpdater
    self.isPaneFocusRealized = isPaneFocusRealized
    self.cancelPendingPaneFocus = cancelPendingPaneFocus
  }

  public func beginRestorableFocusClaim(
    owner: FocusTransitionOwner,
    window: NSWindow?,
    actionContext: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> FocusRestorationHandle {
    let snapshot = captureCurrentFocus(
      window: window,
      actionContext: actionContext,
      reason: reason
    )
    let id = nextRestorationID
    nextRestorationID += 1
    activeRestorations[id] = FocusRestorationState(
      snapshot: snapshot,
      claimingOwner: owner,
      captureRevision: focusRevision
    )
    traceRecorder?.recordRestoreClaimBegan(
      attributes: restorationAttributes(
        for: snapshot,
        restorationID: id,
        claimingOwner: owner,
        captureRevision: focusRevision,
        reason: reason
      )
    )
    return FocusRestorationHandle(id: id, capturedOwner: snapshot.capturedOwner)
  }

  public func beginRestorableFocusClaimAndClaimOwner(
    _ owner: FocusTransitionOwner,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> FocusRestorationHandle {
    cancelPendingFocusIntent()
    let capturedOwner = restorableOwner(for: context)
    let capturedActionContext = context.clearingKeyboardOwner(unless: capturedOwner)
    let snapshot = FocusSnapshot(
      window: nil,
      windowID: context.focusedWindowID,
      capturedOwner: capturedOwner,
      actionContext: capturedActionContext,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: nil,
      firstResponderIsNativeTextInput: false,
      firstResponderHasMarkedText: false,
      modalActive: context.modalState != nil
    )
    traceRecorder?.recordCapture(attributes: attributes(for: snapshot, reason: reason))
    updateFocusPresentation(
      paneID: restorablePaneID(for: capturedActionContext, owner: capturedOwner),
      owner: capturedOwner,
      actionContext: capturedActionContext
    )

    let previousFocusRevision = focusRevision
    focusRevision += 1
    updateFocusPresentation(owner: owner, actionContext: context)

    let id = nextRestorationID
    nextRestorationID += 1
    activeRestorations[id] = FocusRestorationState(
      snapshot: snapshot,
      claimingOwner: owner,
      captureRevision: focusRevision
    )
    traceRecorder?.recordRestoreClaimBegan(
      attributes: restorationAttributes(
        for: snapshot,
        restorationID: id,
        claimingOwner: owner,
        captureRevision: focusRevision,
        reason: reason
      )
    )
    traceRecorder?.recordExplicitClaim(
      attributes: attributes(
        for: snapshot,
        reason: reason,
        currentOwner: capturedOwner,
        restoredOwner: owner,
        appliedRestore: (owner: owner, paneID: nil)
      ).merging([
        "focus.revision.previous": .number(Double(previousFocusRevision)),
        "focus.revision.current": .number(Double(focusRevision)),
      ]) { _, new in new }
    )
    return FocusRestorationHandle(id: id, capturedOwner: snapshot.capturedOwner)
  }

  @discardableResult
  public func finishRestorableFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason
  ) -> Bool {
    finishRestorableFocusClaim(handle, reason: reason, advancesFocusRevision: false)
  }

  @discardableResult
  public func finishRestorableFocusClaimAsFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason
  ) -> Bool {
    finishRestorableFocusClaim(handle, reason: reason, advancesFocusRevision: true)
  }

  private func finishRestorableFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason,
    advancesFocusRevision: Bool
  ) -> Bool {
    guard let state = activeRestorations.removeValue(forKey: handle.id) else {
      return false
    }
    guard state.captureRevision == focusRevision else {
      traceRecorder?.recordRestoreClaimFinished(
        attributes: restorationAttributes(
          for: state.snapshot,
          restorationID: handle.id,
          claimingOwner: state.claimingOwner,
          captureRevision: state.captureRevision,
          currentRevision: focusRevision,
          reason: reason,
          diagnosticCode: "focus_restore_superseded"
        ),
        status: .cancelled
      )
      traceRecorder?.recordRestoreApplied(
        attributes: attributes(
          for: state.snapshot,
          reason: reason,
          currentOwner: state.claimingOwner,
          restoredOwner: FocusTransitionOwner.none,
          appliedRestore: (owner: .none, paneID: nil),
          diagnosticCode: "focus_restore_superseded"
        ),
        status: .cancelled
      )
      return false
    }
    traceRecorder?.recordRestoreClaimFinished(
      attributes: restorationAttributes(
        for: state.snapshot,
        restorationID: handle.id,
        claimingOwner: state.claimingOwner,
        captureRevision: state.captureRevision,
        currentRevision: focusRevision,
        reason: reason
      )
    )
    restore(state.snapshot, reason: reason, currentOwner: state.claimingOwner)
    if advancesFocusRevision {
      focusRevision += 1
    }
    return true
  }

  public func cancelRestorableFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason
  ) {
    guard let state = activeRestorations.removeValue(forKey: handle.id) else {
      return
    }
    traceRecorder?.recordRestoreClaimCancelled(
      attributes: restorationAttributes(
        for: state.snapshot,
        restorationID: handle.id,
        claimingOwner: state.claimingOwner,
        captureRevision: state.captureRevision,
        currentRevision: focusRevision,
        reason: reason
      )
    )
  }

  public func captureCurrentFocus(
    window: NSWindow?,
    actionContext: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> FocusSnapshot {
    let firstResponder = window?.firstResponder
    let firstResponderIsNativeTextInput = Self.isNativeTextInput(firstResponder)
    let firstResponderIsPaneOwnedTextInput = Self.isPaneOwnedTextInput(firstResponder)
    let firstResponderIsComposer = Self.isComposerTextInput(firstResponder)
    let textInputRestoreTarget = Self.textInputRestoreTarget(
      for: firstResponder,
      in: window
    )
    let modalActive = actionContext.modalState != nil || Self.windowHasModalSurface(window)
    let capturedOwner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      modalActive: modalActive
    )
    let capturedActionContext = actionContext.clearingKeyboardOwner(unless: capturedOwner)
    let snapshot = FocusSnapshot(
      window: window,
      windowID: Self.windowID(for: window) ?? actionContext.focusedWindowID,
      capturedOwner: capturedOwner,
      actionContext: capturedActionContext,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: firstResponder,
      textInputRestoreTarget: textInputRestoreTarget,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      firstResponderIsPaneOwnedTextInput: firstResponderIsPaneOwnedTextInput,
      firstResponderHasMarkedText: ShortcutEventAdapter.responderHasMarkedText(firstResponder),
      modalActive: modalActive
    )
    traceRecorder?.recordCapture(attributes: attributes(for: snapshot, reason: reason))
    recordDivergenceIfNeeded(snapshot: snapshot, reason: reason)
    updateFocusPresentation(owner: snapshot.capturedOwner, actionContext: capturedActionContext)
    return snapshot
  }

  public func restore(
    _ snapshot: FocusSnapshot,
    reason: FocusTransitionReason,
    currentOwner: FocusTransitionOwner = .commandPalette
  ) {
    restoreStarted(snapshot, reason)
    traceRecorder?.recordRestoreRequested(
      attributes: attributes(
        for: snapshot,
        reason: reason,
        currentOwner: currentOwner,
        restoredOwner: snapshot.capturedOwner
      )
    )

    let applied = applyRestore(snapshot)
    updateFocusPresentation(
      paneID: applied.restoredPaneID,
      owner: applied.restoredOwner,
      actionContext: snapshot.actionContext
    )
    traceRecorder?.recordRestoreApplied(
      attributes: attributes(
        for: snapshot,
        reason: reason,
        currentOwner: currentOwner,
        restoredOwner: applied.restoredOwner,
        appliedRestore: (
          owner: applied.restoredOwner,
          paneID: applied.restoredPaneID
        ),
        diagnosticCode: applied.diagnosticCode
      ),
      status: applied.succeeded ? .succeeded : .failed
    )
  }

  public func syncFocusPresentation(
    window: NSWindow?,
    actionContext: ActionContextSnapshot
  ) {
    let firstResponder = window?.firstResponder
    let firstResponderIsNativeTextInput = Self.isNativeTextInput(firstResponder)
    let firstResponderIsComposer = Self.isComposerTextInput(firstResponder)
    let owner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      modalActive: actionContext.modalState != nil || Self.windowHasModalSurface(window)
    )
    updateFocusPresentation(owner: owner, actionContext: actionContext)
  }

  @discardableResult
  public func claimFocusOwner(
    _ owner: FocusTransitionOwner,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> ActionDispatchResult {
    guard owner == .composer || owner == .nativeTextInput || owner == .modal || owner == .none
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Explicit focus owner claim requires a non-pane owner.",
          diagnosticCode: "invalid_focus_owner_claim"
        ))
    }
    cancelPendingFocusIntent()
    let previousFocusRevision = focusRevision
    focusRevision += 1
    updateFocusPresentation(owner: owner, actionContext: context)
    let snapshot = FocusSnapshot(
      window: nil,
      windowID: context.focusedWindowID,
      capturedOwner: focusOwner(for: context),
      actionContext: context,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: nil,
      firstResponderIsNativeTextInput: false,
      firstResponderHasMarkedText: false,
      modalActive: context.modalState != nil
    )
    traceRecorder?.recordExplicitClaim(
      attributes: attributes(
        for: snapshot,
        reason: reason,
        currentOwner: FocusTransitionOwner.none,
        restoredOwner: owner,
        appliedRestore: (owner: owner, paneID: nil)
      ).merging([
        "focus.revision.previous": .number(Double(previousFocusRevision)),
        "focus.revision.current": .number(Double(focusRevision)),
      ]) { _, new in new }
    )
    return .succeeded(ActionDispatchReceipt(actionID: "focus.claim"))
  }

  @discardableResult
  public func focusPane(
    _ paneID: PaneContentID,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> ActionDispatchResult {
    let restoredOwner = paneOwner(for: paneID, in: context)
    cancelPendingFocusIntent()
    let previousFocusRevision = focusRevision
    let result = dispatchPaneFocus(paneID, context)
    if result.succeeded {
      focusRevision += 1
    }
    let realized = result.succeeded && isPaneFocusRealized(paneID, context)
    if result.succeeded && !realized {
      pendingPaneFocus = PendingPaneFocus(
        paneID: paneID,
        owner: restoredOwner,
        actionContext: context
      )
    }
    updateFocusPresentation(
      paneID: realized ? paneID : nil,
      owner: realized ? restoredOwner : .none,
      actionContext: context
    )
    let snapshot = FocusSnapshot(
      window: nil,
      windowID: context.focusedWindowID,
      capturedOwner: focusOwner(for: context),
      actionContext: context,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: nil,
      firstResponderIsNativeTextInput: false,
      firstResponderHasMarkedText: false,
      modalActive: context.modalState != nil
    )
    traceRecorder?.recordRestoreApplied(
      attributes: attributes(
        for: snapshot,
        reason: reason,
        currentOwner: FocusTransitionOwner.none,
        restoredOwner: realized ? restoredOwner : .none,
        appliedRestore: (
          owner: realized ? restoredOwner : .none,
          paneID: realized ? paneID : nil
        ),
        diagnosticCode: realized
          ? nil
          : result.succeeded
            ? "pane_focus_realization_pending"
            : "pane_focus_restore_failed"
      ),
      status: realized ? .succeeded : .failed
    )
    if realized {
      traceRecorder?.recordExplicitClaim(
        attributes: attributes(
          for: snapshot,
          reason: reason,
          currentOwner: FocusTransitionOwner.none,
          restoredOwner: restoredOwner,
          appliedRestore: (owner: restoredOwner, paneID: paneID)
        ).merging([
          "focus.revision.previous": .number(Double(previousFocusRevision)),
          "focus.revision.current": .number(Double(focusRevision)),
        ]) { _, new in new }
      )
    }
    return result
  }

  public func realizePendingPaneFocus(_ paneID: PaneContentID, windowID: String) {
    guard let pendingPaneFocus,
      pendingPaneFocus.paneID == paneID,
      matches(windowID, intendedWindowID: pendingPaneFocus.actionContext.focusedWindowID)
    else {
      return
    }
    self.pendingPaneFocus = nil
    updateFocusPresentation(
      paneID: paneID,
      owner: pendingPaneFocus.owner,
      actionContext: pendingPaneFocus.actionContext
    )
  }

  public func bindMainWindow(_ window: NSWindow) {
    mainWindow = window
  }

  private func cancelPendingFocusIntent() {
    pendingPaneFocus = nil
    cancelPendingPaneFocus()
  }

  private func matches(_ windowID: String, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else {
      return true
    }
    if intendedWindowID == "main-window" {
      return mainWindow.map { String($0.windowNumber) } == windowID
    }
    return intendedWindowID == windowID
  }

  public func routeContext(
    for event: NSEvent,
    currentActionContext: () -> ActionContextSnapshot,
    firstResponder: NSResponder?,
    focusedWindowID: String?,
    windowHasModalSurface: Bool
  ) -> ShortcutRouteContext {
    var actionContext =
      event.window.flatMap(AppShellRouteContextProvider.actionContextForWindow)
      ?? currentActionContext()
    actionContext.focusedWindowID = focusedWindowID
    let firstResponderIsNativeTextInput = Self.isNativeTextInput(firstResponder)
    let firstResponderIsComposer = Self.isComposerTextInput(firstResponder)
    let modalState: ShortcutModalState =
      actionContext.modalState == nil && !windowHasModalSurface ? .inactive : .active
    let owner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      modalActive: modalState == .active
    )
    actionContext = actionContext.clearingKeyboardOwner(unless: owner)
    updateFocusPresentation(owner: owner, actionContext: actionContext)

    return ShortcutRouteContext(
      activeContexts: AppShellRouteContextProvider.activeContextsForCoordinator(
        actionContext,
        composerFocused: owner == .composer
      ),
      modalState: modalState,
      commandPaletteOpen: isCommandPaletteOpen(),
      composerFocused: owner == .composer,
      nativeTextInputFocused: owner == .nativeTextInput,
      firstResponderHasMarkedText: ShortcutEventAdapter.responderHasMarkedText(firstResponder),
      paneKeyboardFocused: owner == .terminal || owner == .pane,
      terminalFocused: owner == .terminal,
      actionContext: actionContext
    )
  }

  private func applyRestore(_ snapshot: FocusSnapshot) -> FocusRestorationResult {
    switch snapshot.capturedOwner {
    case .nativeTextInput:
      return restoreNativeTextInput(snapshot)
    case .composer:
      return restoreCapturedResponder(
        snapshot,
        owner: .composer,
        staleDiagnosticCode: "composer_restore_stale_responder",
        rejectedDiagnosticCode: "composer_restore_rejected"
      )
    case .pane where snapshot.firstResponder != nil:
      return restoreCapturedResponder(
        snapshot,
        owner: .pane,
        restoredPaneID: snapshot.keyboardOwnerPane?.id ?? fallbackPaneID(for: snapshot),
        staleDiagnosticCode: "pane_text_input_restore_stale_responder",
        rejectedDiagnosticCode: "pane_text_input_restore_rejected"
      )
    case .terminal, .pane:
      guard let paneID = snapshot.keyboardOwnerPane?.id ?? fallbackPaneID(for: snapshot) else {
        return FocusRestorationResult(
          succeeded: false,
          restoredOwner: .none,
          restoredPaneID: nil,
          diagnosticCode: "pane_restore_missing"
        )
      }
      updateFocusPresentation(
        paneID: paneID,
        owner: snapshot.capturedOwner,
        actionContext: snapshot.actionContext
      )
      let result = dispatchPaneFocus(paneID, snapshot.actionContext)
      return FocusRestorationResult(
        succeeded: result.succeeded,
        restoredOwner: result.succeeded ? snapshot.capturedOwner : .none,
        restoredPaneID: result.succeeded ? paneID : nil,
        diagnosticCode: result.succeeded ? nil : "pane_focus_restore_failed"
      )
    case .commandPalette, .modal, .none:
      return FocusRestorationResult(
        succeeded: false,
        restoredOwner: .none,
        restoredPaneID: nil,
        diagnosticCode: "focus_restore_skipped"
      )
    }
  }

  private func restoreNativeTextInput(
    _ snapshot: FocusSnapshot
  ) -> FocusRestorationResult {
    restoreCapturedResponder(
      snapshot,
      owner: .nativeTextInput,
      staleDiagnosticCode: "native_text_input_restore_stale_responder",
      rejectedDiagnosticCode: "native_text_input_restore_rejected"
    )
  }

  private func restoreCapturedResponder(
    _ snapshot: FocusSnapshot,
    owner: FocusTransitionOwner,
    restoredPaneID: PaneContentID? = nil,
    staleDiagnosticCode: String,
    rejectedDiagnosticCode: String
  ) -> FocusRestorationResult {
    guard
      let window = snapshot.window,
      let responder = snapshot.firstResponder,
      Self.window(containing: responder) === window
    else {
      return restoreFallbackPane(
        snapshot,
        diagnosticCode: staleDiagnosticCode
      )
    }

    let succeeded = window.makeFirstResponder(responder)
    guard succeeded else {
      return restoreFallbackPane(
        snapshot,
        diagnosticCode: rejectedDiagnosticCode
      )
    }
    return FocusRestorationResult(
      succeeded: true,
      restoredOwner: owner,
      restoredPaneID: restoredPaneID,
      diagnosticCode: nil
    )
  }

  private func restoreFallbackPane(
    _ snapshot: FocusSnapshot,
    diagnosticCode: String
  ) -> FocusRestorationResult {
    guard let paneID = fallbackPaneID(for: snapshot) else {
      return FocusRestorationResult(
        succeeded: false,
        restoredOwner: .none,
        restoredPaneID: nil,
        diagnosticCode: diagnosticCode
      )
    }
    let restoredOwner = paneOwner(for: paneID, in: snapshot.actionContext)
    updateFocusPresentation(
      paneID: paneID,
      owner: restoredOwner,
      actionContext: snapshot.actionContext
    )
    let result = dispatchPaneFocus(paneID, snapshot.actionContext)
    return FocusRestorationResult(
      succeeded: result.succeeded,
      restoredOwner: result.succeeded ? restoredOwner : .none,
      restoredPaneID: result.succeeded ? paneID : nil,
      diagnosticCode: result.succeeded ? diagnosticCode : "pane_focus_restore_failed"
    )
  }

  private func fallbackPaneID(for snapshot: FocusSnapshot) -> PaneContentID? {
    snapshot.actionContext.deliveryTargetPane?.id
      ?? snapshot.actionContext.selectedPane?.id
      ?? snapshot.actionContext.keyboardOwnerPane?.id
      ?? snapshot.lastTerminalLikePaneID
  }

  private func restorableOwner(for context: ActionContextSnapshot) -> FocusTransitionOwner {
    if let keyboardOwnerPane = context.keyboardOwnerPane {
      return keyboardOwnerPane.kind.isTerminalLike ? .terminal : .pane
    }
    if context.modalState != nil {
      return .modal
    }
    if let pane = context.deliveryTargetPane ?? context.selectedPane {
      return pane.kind.isTerminalLike ? .terminal : .pane
    }
    if context.lastTerminalLikePane != nil {
      return .terminal
    }
    return .none
  }

  private func restorablePaneID(
    for context: ActionContextSnapshot,
    owner: FocusTransitionOwner
  ) -> PaneContentID? {
    switch owner {
    case .terminal, .pane:
      return context.keyboardOwnerPane?.id
        ?? context.deliveryTargetPane?.id
        ?? context.selectedPane?.id
        ?? (owner == .terminal ? context.lastTerminalLikePane?.id : nil)
    case .commandPalette, .composer, .nativeTextInput, .modal, .none:
      return nil
    }
  }

  private func paneOwner(
    for paneID: PaneContentID,
    in context: ActionContextSnapshot
  ) -> FocusTransitionOwner {
    let paneKind =
      context.deliveryTargetPane?.id == paneID
      ? context.deliveryTargetPane?.kind
      : context.selectedPane?.id == paneID
        ? context.selectedPane?.kind
        : context.keyboardOwnerPane?.id == paneID
          ? context.keyboardOwnerPane?.kind
          : nil
    if paneKind?.isTerminalLike == true || context.lastTerminalLikePane?.id == paneID {
      return .terminal
    }
    return .pane
  }

  private func updateFocusPresentation(
    owner: FocusTransitionOwner,
    actionContext: ActionContextSnapshot
  ) {
    updateFocusPresentation(
      paneID: actionContext.keyboardOwnerPane?.id,
      owner: owner,
      actionContext: actionContext
    )
  }

  private func updateFocusPresentation(
    paneID: PaneContentID?,
    owner: FocusTransitionOwner,
    actionContext: ActionContextSnapshot
  ) {
    switch owner {
    case .terminal, .pane:
      focusPresentationUpdater(paneID, actionContext)
    case .commandPalette, .composer, .nativeTextInput, .modal, .none:
      focusPresentationUpdater(nil, actionContext)
    }
  }

  private func currentOwner(
    actionContext: ActionContextSnapshot,
    firstResponderIsComposer: Bool,
    firstResponderIsNativeTextInput: Bool,
    modalActive: Bool
  ) -> FocusTransitionOwner {
    if isCommandPaletteOpen() {
      return .commandPalette
    }
    if firstResponderIsComposer || isComposerFocused() {
      return .composer
    }
    if modalActive {
      return .modal
    }
    if firstResponderIsNativeTextInput {
      return .nativeTextInput
    }
    return focusOwner(for: actionContext, modalActive: modalActive)
  }

  private func focusOwner(
    for context: ActionContextSnapshot,
    modalActive: Bool? = nil
  ) -> FocusTransitionOwner {
    if context.keyboardOwnerPane?.kind.isTerminalLike == true {
      return .terminal
    }
    if context.keyboardOwnerPane != nil {
      return .pane
    }
    if modalActive ?? (context.modalState != nil) {
      return .modal
    }
    return .none
  }

  private func attributes(
    for snapshot: FocusSnapshot,
    reason: FocusTransitionReason,
    currentOwner: FocusTransitionOwner? = nil,
    restoredOwner: FocusTransitionOwner? = nil,
    appliedRestore: (owner: FocusTransitionOwner, paneID: PaneContentID?)? = nil,
    diagnosticCode: String? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    let focusedPaneID = appliedRestore.map(\.paneID) ?? snapshot.keyboardOwnerPane?.id
    let focusedPaneKind =
      appliedRestore.map {
        paneKind(for: $0.paneID, restoredOwner: $0.owner, in: snapshot.actionContext)
      } ?? snapshot.keyboardOwnerPane?.kind
    let routeNativeTextInputFocused =
      appliedRestore.map { $0.owner == .nativeTextInput }
      ?? (snapshot.capturedOwner == .nativeTextInput)
    let routeTerminalFocused =
      appliedRestore.map { $0.owner == .terminal }
      ?? (snapshot.capturedOwner == .terminal)
    let routePaneKeyboardFocused =
      appliedRestore.map { $0.owner == .terminal || $0.owner == .pane }
      ?? (snapshot.capturedOwner == .terminal || snapshot.capturedOwner == .pane)
    let routeComposerFocused =
      appliedRestore.map { $0.owner == .composer }
      ?? (snapshot.capturedOwner == .composer)

    return [
      "focus.reason": .string(reason.rawValue),
      "focus.owner.current": ownerAttribute(currentOwner ?? snapshot.capturedOwner),
      "focus.owner.captured": ownerAttribute(snapshot.capturedOwner),
      "focus.owner.restored": restoredOwner.map(ownerAttribute) ?? .null,
      "window.id": stringOrNull(snapshot.windowID),
      "appkit.first_responder.class": stringOrNull(snapshot.firstResponderClassName),
      "appkit.first_responder.is_text_input": .bool(snapshot.firstResponderIsTextInput),
      "appkit.first_responder.is_native_text_input": .bool(
        snapshot.firstResponderIsNativeTextInput),
      "appkit.first_responder.has_marked_text": .bool(snapshot.firstResponderHasMarkedText),
      "pane.focused.id": stringOrNull(focusedPaneID?.rawValue),
      "pane.focused.kind": stringOrNull(focusedPaneKind?.rawValue),
      "pane.selected.id": stringOrNull(snapshot.actionContext.selectedPane?.id.rawValue),
      "pane.selected.kind": stringOrNull(snapshot.actionContext.selectedPane?.kind.rawValue),
      "pane.delivery_target.id": stringOrNull(
        snapshot.actionContext.deliveryTargetPane?.id.rawValue
      ),
      "pane.delivery_target.kind": stringOrNull(
        snapshot.actionContext.deliveryTargetPane?.kind.rawValue
      ),
      "pane.last_terminal_like.id": stringOrNull(snapshot.lastTerminalLikePaneID?.rawValue),
      "terminal_runtime.focused_pane.id": stringOrNull(
        snapshot.terminalRuntimeFocusedPaneID?.rawValue
      ),
      "route.command_palette_open": .bool(isCommandPaletteOpen()),
      "route.composer_focused": .bool(routeComposerFocused),
      "route.native_text_input_focused": .bool(routeNativeTextInputFocused),
      "route.pane_keyboard_focused": .bool(routePaneKeyboardFocused),
      "route.terminal_focused": .bool(routeTerminalFocused),
      "route.modal_active": .bool(snapshot.modalActive),
      "diagnostic.code": stringOrNull(diagnosticCode),
    ]
  }

  private func restorationAttributes(
    for snapshot: FocusSnapshot,
    restorationID: Int,
    claimingOwner: FocusTransitionOwner,
    captureRevision: Int,
    currentRevision: Int? = nil,
    reason: FocusTransitionReason,
    diagnosticCode: String? = nil
  ) -> [String: RuntimeTraceAttributeValue] {
    attributes(
      for: snapshot,
      reason: reason,
      currentOwner: claimingOwner,
      diagnosticCode: diagnosticCode
    ).merging([
      "focus.restoration.id": .number(Double(restorationID)),
      "focus.owner.claiming": ownerAttribute(claimingOwner),
      "focus.revision.capture": .number(Double(captureRevision)),
      "focus.revision.current": currentRevision.map { .number(Double($0)) } ?? .null,
    ]) { _, new in new }
  }

  private func paneKind(
    for paneID: PaneContentID?,
    restoredOwner: FocusTransitionOwner,
    in context: ActionContextSnapshot
  ) -> PaneKind? {
    guard let paneID else {
      return nil
    }
    if context.deliveryTargetPane?.id == paneID {
      return context.deliveryTargetPane?.kind
    }
    if context.selectedPane?.id == paneID {
      return context.selectedPane?.kind
    }
    if context.keyboardOwnerPane?.id == paneID {
      return context.keyboardOwnerPane?.kind
    }
    if restoredOwner == .terminal {
      return .terminal
    }
    return nil
  }

  private func recordDivergenceIfNeeded(snapshot: FocusSnapshot, reason: FocusTransitionReason) {
    guard
      snapshot.capturedOwner == .terminal,
      let productPaneID = snapshot.keyboardOwnerPane?.id,
      let terminalPaneID = snapshot.terminalRuntimeFocusedPaneID,
      productPaneID != terminalPaneID
    else {
      return
    }
    traceRecorder?.recordDivergenceDetected(
      diagnosticCode: "focus_terminal_runtime_disagreement",
      attributes: attributes(for: snapshot, reason: reason)
    )
  }

  private func ownerAttribute(_ owner: FocusTransitionOwner) -> RuntimeTraceAttributeValue {
    owner == .none ? .null : .string(owner.rawValue)
  }

  private func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }

  private struct FocusRestorationState {
    let snapshot: FocusSnapshot
    let claimingOwner: FocusTransitionOwner
    let captureRevision: Int
  }

  private struct PendingPaneFocus {
    let paneID: PaneContentID
    let owner: FocusTransitionOwner
    let actionContext: ActionContextSnapshot
  }

  @MainActor
  private static func isNativeTextInput(_ responder: NSResponder?) -> Bool {
    guard responder is NSTextInputClient else {
      return false
    }
    if isPaneOwnedTextInput(responder) {
      return false
    }
    if responder is ComposerOwnedTextInputResponder {
      return false
    }
    return responder.map { String(describing: type(of: $0)) } != "IbudoGhosttyTerminalView"
  }

  @MainActor
  private static func isPaneOwnedTextInput(_ responder: NSResponder?) -> Bool {
    guard let responder else {
      return false
    }
    if responder is PaneOwnedTextInputResponder || responder is BrowserOwnedTextInputResponder {
      return true
    }
    if let responderView = responder as? NSView {
      var ancestor = responderView.superview
      while let view = ancestor {
        if view is PaneOwnedTextInputResponder || view is BrowserOwnedTextInputResponder {
          return true
        }
        ancestor = view.superview
      }
    }
    guard
      let fieldEditor = responder as? NSTextView,
      fieldEditor.isFieldEditor
    else {
      return false
    }
    return fieldEditor.delegate is PaneOwnedTextInputResponder
      || fieldEditor.delegate is BrowserOwnedTextInputResponder
  }

  private static func isComposerTextInput(_ responder: NSResponder?) -> Bool {
    responder is ComposerOwnedTextInputResponder
  }

  private static func textInputRestoreTarget(
    for responder: NSResponder?,
    in window: NSWindow?
  ) -> NSResponder? {
    guard
      let responder,
      let fieldEditor = responder as? NSTextView,
      fieldEditor.isFieldEditor
    else {
      return responder
    }
    return fieldEditorOwner(for: fieldEditor, in: window) ?? responder
  }

  private static func fieldEditorOwner(
    for fieldEditor: NSTextView,
    in window: NSWindow?
  ) -> NSResponder? {
    if let control = fieldEditor.delegate as? NSControl,
      control.window === window
    {
      return control
    }
    return control(in: window?.contentView, owning: fieldEditor)
  }

  private static func control(in view: NSView?, owning fieldEditor: NSTextView) -> NSControl? {
    guard let view else {
      return nil
    }
    if let control = view as? NSControl,
      control.currentEditor() === fieldEditor
    {
      return control
    }
    for subview in view.subviews {
      if let control = control(in: subview, owning: fieldEditor) {
        return control
      }
    }
    return nil
  }

  private static func window(containing responder: NSResponder) -> NSWindow? {
    if let view = responder as? NSView {
      return view.window
    }
    if let window = responder as? NSWindow {
      return window
    }
    return nil
  }

  private static func windowID(for window: NSWindow?) -> String? {
    window.map { String($0.windowNumber) }
  }

  private static func windowHasModalSurface(_ window: NSWindow?) -> Bool {
    guard let window else {
      return false
    }
    return window.attachedSheet != nil || window.sheetParent != nil
  }
}

extension ActionContextSnapshot {
  fileprivate func clearingKeyboardOwner(
    unless owner: FocusTransitionOwner
  ) -> ActionContextSnapshot {
    switch owner {
    case .terminal, .pane:
      return self
    case .commandPalette, .composer, .nativeTextInput, .modal, .none:
      var context = self
      context.keyboardOwnerPane = nil
      return context
    }
  }
}

extension ActionDispatchResult {
  fileprivate var succeeded: Bool {
    if case .succeeded = self {
      return true
    }
    return false
  }
}
