import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

@MainActor
public final class FocusTransitionCoordinator {
  public typealias PaneFocusDispatcher =
    @MainActor (PaneContentID, ActionContextSnapshot) -> ActionDispatchResult
  public typealias TerminalRuntimeFocusedPaneIDProvider = @MainActor () -> PaneContentID?
  public typealias RestoreStarted = @MainActor (FocusSnapshot, FocusTransitionReason) -> Void
  public typealias FocusPresentationUpdater =
    @MainActor (PaneContentID?, ActionContextSnapshot) -> Void
  public typealias FocusRevisionUpdater =
    @MainActor (UInt64, PaneContentID, ActionContextSnapshot) -> Void
  public typealias PaneFocusRealizationProvider =
    @MainActor (PaneContentID, ActionContextSnapshot) -> Bool

  private let dispatchPaneFocus: PaneFocusDispatcher
  private let dispatchPaneFocusWithoutDiagnostics: PaneFocusDispatcher?
  private let terminalRuntimeFocusedPaneID: TerminalRuntimeFocusedPaneIDProvider
  private let diagnostics: FocusTransitionDiagnostics
  private let isComposerFocused: @MainActor () -> Bool
  private let restoreStarted: RestoreStarted
  private let focusPresentationUpdater: FocusPresentationUpdater
  private let focusRevisionUpdater: FocusRevisionUpdater
  private let isPaneFocusRealized: PaneFocusRealizationProvider
  private let restorePaneResponder: @MainActor (PaneContentID, NSResponder, NSWindow) -> Bool?
  private let cancelPendingPaneFocus: @MainActor () -> Void
  private let currentActionContext: @MainActor (ActionContextSnapshot) -> ActionContextSnapshot?
  private var focusRevision = 0
  private var lastPresentationKey: PresentationKey?
  private var pendingPaneFocus: PendingPaneFocus?
  private weak var mainWindow: NSWindow?
  private var nextRestorationID = 0
  private var activeRestorations: [Int: FocusRestorationState] = [:]

  public var transitionRevision: UInt64 {
    UInt64(focusRevision)
  }

  var activeRestorationCountForTesting: Int {
    activeRestorations.count
  }

  public init(
    dispatchPaneFocus: @escaping PaneFocusDispatcher = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Pane focus dispatch unavailable",
          diagnosticCode: "pane_focus_dispatch_unavailable"
        )
      )
    },
    dispatchPaneFocusWithoutDiagnostics: PaneFocusDispatcher? = nil,
    requestComposerFocus _: @escaping @MainActor () -> Bool = { false },
    terminalRuntimeFocusedPaneID: @escaping TerminalRuntimeFocusedPaneIDProvider = { nil },
    isCommandPaletteOpen: @escaping @MainActor () -> Bool = { false },
    isComposerFocused: @escaping @MainActor () -> Bool = { false },
    traceRecorder: FocusTransitionTraceRecorder? = nil,
    restoreStarted: @escaping RestoreStarted = { _, _ in },
    focusPresentationUpdater: @escaping FocusPresentationUpdater = { _, _ in },
    focusRevisionUpdater: @escaping FocusRevisionUpdater = { _, _, _ in },
    isPaneFocusRealized: @escaping PaneFocusRealizationProvider = { _, _ in true },
    restorePaneResponder: @escaping @MainActor (PaneContentID, NSResponder, NSWindow) -> Bool? = {
      _, _, _ in nil
    },
    cancelPendingPaneFocus: @escaping @MainActor () -> Void = {},
    currentActionContext:
      @escaping @MainActor (ActionContextSnapshot) -> ActionContextSnapshot? = { _ in nil }
  ) {
    self.dispatchPaneFocus = dispatchPaneFocus
    self.dispatchPaneFocusWithoutDiagnostics = dispatchPaneFocusWithoutDiagnostics
    self.terminalRuntimeFocusedPaneID = terminalRuntimeFocusedPaneID
    self.diagnostics = FocusTransitionDiagnostics(
      traceRecorder: traceRecorder,
      isCommandPaletteOpen: isCommandPaletteOpen
    )
    self.isComposerFocused = isComposerFocused
    self.restoreStarted = restoreStarted
    self.focusPresentationUpdater = focusPresentationUpdater
    self.focusRevisionUpdater = focusRevisionUpdater
    self.isPaneFocusRealized = isPaneFocusRealized
    self.restorePaneResponder = restorePaneResponder
    self.cancelPendingPaneFocus = cancelPendingPaneFocus
    self.currentActionContext = currentActionContext
  }

  public func beginRestorableFocusClaim(
    owner: FocusTransitionOwner,
    window: NSWindow?,
    actionContext: ActionContextSnapshot,
    reason: FocusTransitionReason,
    recordsDiagnostics: Bool = true
  ) -> FocusRestorationHandle {
    let snapshot = captureCurrentFocus(
      window: window,
      actionContext: actionContext,
      reason: reason,
      recordsDiagnostics: recordsDiagnostics
    )
    cancelPendingFocusIntent()
    let id = nextRestorationID
    nextRestorationID += 1
    activeRestorations[id] = FocusRestorationState(
      snapshot: snapshot,
      claimingOwner: owner,
      captureRevision: focusRevision,
      recordsDiagnostics: recordsDiagnostics
    )
    if recordsDiagnostics {
      diagnostics.traceRecorder?.recordRestoreClaimBegan(
        attributes: diagnostics.restorationAttributes(
          for: snapshot,
          restorationID: id,
          claimingOwner: owner,
          captureRevision: focusRevision,
          reason: reason
        )
      )
    }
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
    diagnostics.traceRecorder?.recordCapture(
      attributes: diagnostics.attributes(for: snapshot, reason: reason))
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
      captureRevision: focusRevision,
      recordsDiagnostics: true
    )
    diagnostics.traceRecorder?.recordRestoreClaimBegan(
      attributes: diagnostics.restorationAttributes(
        for: snapshot,
        restorationID: id,
        claimingOwner: owner,
        captureRevision: focusRevision,
        reason: reason
      )
    )
    diagnostics.traceRecorder?.recordExplicitClaim(
      attributes: diagnostics.attributes(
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
    finishRestorableFocusClaim(handle, reason: reason, advancesFocusRevision: false) != nil
  }

  @discardableResult
  public func finishRestorableFocusClaimAsFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason
  ) -> Bool {
    finishRestorableFocusClaim(handle, reason: reason, advancesFocusRevision: true) != nil
  }

  public func finishRestorableFocusClaimRequiringSuccessfulRestore(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason,
    recordsDiagnostics: Bool = true
  ) -> Bool {
    finishRestorableFocusClaim(
      handle,
      reason: reason,
      advancesFocusRevision: false,
      recordsDiagnostics: recordsDiagnostics)?.succeeded == true
  }

  private func finishRestorableFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason,
    advancesFocusRevision: Bool,
    recordsDiagnostics: Bool = true
  ) -> FocusRestorationResult? {
    guard let state = activeRestorations.removeValue(forKey: handle.id) else {
      return nil
    }
    let shouldRecordDiagnostics = recordsDiagnostics && state.recordsDiagnostics
    guard state.captureRevision == focusRevision else {
      if shouldRecordDiagnostics {
        diagnostics.traceRecorder?.recordRestoreClaimFinished(
          attributes: diagnostics.restorationAttributes(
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
        diagnostics.traceRecorder?.recordRestoreApplied(
          attributes: diagnostics.attributes(
            for: state.snapshot,
            reason: reason,
            currentOwner: state.claimingOwner,
            restoredOwner: FocusTransitionOwner.none,
            appliedRestore: (owner: .none, paneID: nil),
            diagnosticCode: "focus_restore_superseded"
          ),
          status: .cancelled
        )
      }
      return nil
    }
    if shouldRecordDiagnostics {
      diagnostics.traceRecorder?.recordRestoreClaimFinished(
        attributes: diagnostics.restorationAttributes(
          for: state.snapshot,
          restorationID: handle.id,
          claimingOwner: state.claimingOwner,
          captureRevision: state.captureRevision,
          currentRevision: focusRevision,
          reason: reason
        )
      )
    }
    let result = restoreResult(
      state.snapshot,
      reason: reason,
      currentOwner: state.claimingOwner,
      recordsDiagnostics: shouldRecordDiagnostics)
    if advancesFocusRevision {
      focusRevision += 1
    }
    return result
  }

  public func cancelRestorableFocusClaim(
    _ handle: FocusRestorationHandle,
    reason: FocusTransitionReason
  ) {
    guard let state = activeRestorations.removeValue(forKey: handle.id) else {
      return
    }
    if state.recordsDiagnostics {
      diagnostics.traceRecorder?.recordRestoreClaimCancelled(
        attributes: diagnostics.restorationAttributes(
          for: state.snapshot,
          restorationID: handle.id,
          claimingOwner: state.claimingOwner,
          captureRevision: state.captureRevision,
          currentRevision: focusRevision,
          reason: reason
        )
      )
    }
  }

  public func captureCurrentFocus(
    window: NSWindow?,
    actionContext: ActionContextSnapshot,
    reason: FocusTransitionReason,
    recordsDiagnostics: Bool = true
  ) -> FocusSnapshot {
    let firstResponder = window?.firstResponder
    let firstResponderIsNativeTextInput = FocusResponderAdapter.isNativeTextInput(firstResponder)
    let firstResponderIsPaneOwnedTextInput = FocusResponderAdapter.isPaneOwnedTextInput(
      firstResponder)
    let firstResponderIsComposer = FocusResponderAdapter.isComposerTextInput(firstResponder)
    let textInputRestoreTarget = FocusResponderAdapter.textInputRestoreTarget(
      for: firstResponder,
      in: window
    )
    let modalActive =
      actionContext.modalState != nil || FocusResponderAdapter.windowHasModalSurface(window)
    let capturedOwner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      firstResponderIsInPanel: FocusResponderAdapter.isInPanel(firstResponder),
      modalActive: modalActive
    )
    let capturedActionContext = actionContext.clearingKeyboardOwner(unless: capturedOwner)
    let snapshot = FocusSnapshot(
      window: window,
      windowID: FocusResponderAdapter.windowID(for: window) ?? actionContext.focusedWindowID,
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
    if recordsDiagnostics {
      diagnostics.traceRecorder?.recordCapture(
        attributes: diagnostics.attributes(for: snapshot, reason: reason))
      diagnostics.recordDivergenceIfNeeded(snapshot: snapshot, reason: reason)
    }
    updateFocusPresentation(owner: snapshot.capturedOwner, actionContext: capturedActionContext)
    return snapshot
  }

  public func restore(
    _ snapshot: FocusSnapshot,
    reason: FocusTransitionReason,
    currentOwner: FocusTransitionOwner = .commandPalette
  ) {
    _ = restoreResult(snapshot, reason: reason, currentOwner: currentOwner)
  }

  private func restoreResult(
    _ snapshot: FocusSnapshot,
    reason: FocusTransitionReason,
    currentOwner: FocusTransitionOwner,
    recordsDiagnostics: Bool = true
  ) -> FocusRestorationResult {
    restoreStarted(snapshot, reason)
    if recordsDiagnostics {
      diagnostics.traceRecorder?.recordRestoreRequested(
        attributes: diagnostics.attributes(
          for: snapshot,
          reason: reason,
          currentOwner: currentOwner,
          restoredOwner: snapshot.capturedOwner
        )
      )
    }

    let applied = applyRestore(snapshot, recordsDiagnostics: recordsDiagnostics)
    updateFocusPresentation(
      paneID: applied.restoredPaneID,
      owner: applied.restoredOwner,
      actionContext: applied.replacementContext ?? snapshot.actionContext
    )
    if recordsDiagnostics {
      diagnostics.traceRecorder?.recordRestoreApplied(
        attributes: diagnostics.attributes(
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
    return applied
  }

  public func syncFocusPresentation(
    window: NSWindow?,
    actionContext: ActionContextSnapshot
  ) {
    let firstResponder = window?.firstResponder
    let firstResponderIsNativeTextInput = FocusResponderAdapter.isNativeTextInput(firstResponder)
    let firstResponderIsComposer = FocusResponderAdapter.isComposerTextInput(firstResponder)
    let owner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      firstResponderIsInPanel: FocusResponderAdapter.isInPanel(firstResponder),
      modalActive: actionContext.modalState != nil
        || FocusResponderAdapter.windowHasModalSurface(window)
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
      window: NSApplication.shared.windows.first {
        String($0.windowNumber) == resolvedWindowID(context.focusedWindowID)
      },
      windowID: context.focusedWindowID,
      capturedOwner: focusOwner(for: context),
      actionContext: context,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: nil,
      firstResponderIsNativeTextInput: false,
      firstResponderHasMarkedText: false,
      modalActive: context.modalState != nil
    )
    diagnostics.traceRecorder?.recordExplicitClaim(
      attributes: diagnostics.attributes(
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
      focusRevisionUpdater(UInt64(focusRevision), paneID, context)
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
      window: NSApplication.shared.windows.first {
        String($0.windowNumber) == resolvedWindowID(context.focusedWindowID)
      },
      windowID: context.focusedWindowID,
      capturedOwner: focusOwner(for: context),
      actionContext: context,
      terminalRuntimeFocusedPaneID: terminalRuntimeFocusedPaneID(),
      firstResponder: nil,
      firstResponderIsNativeTextInput: false,
      firstResponderHasMarkedText: false,
      modalActive: context.modalState != nil
    )
    diagnostics.traceRecorder?.recordRestoreApplied(
      attributes: diagnostics.attributes(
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
      diagnostics.traceRecorder?.recordExplicitClaim(
        attributes: diagnostics.attributes(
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

  public func resolvedWindowID(_ intendedWindowID: String?) -> String? {
    guard intendedWindowID == "main-window" else { return intendedWindowID }
    return mainWindow.map { String($0.windowNumber) } ?? intendedWindowID
  }

  public func invalidatePendingFocus() {
    focusRevision += 1
    cancelPendingFocusIntent()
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
    routeContext(
      for: event,
      actionContext: event.window.flatMap(AppShellRouteContextProvider.actionContext(for:))
        ?? currentActionContext(),
      firstResponder: firstResponder,
      focusedWindowID: focusedWindowID,
      windowHasModalSurface: windowHasModalSurface
    )
  }

  /// `resolvedActionContext` is the context the caller already read for this event.
  public func routeContext(
    for event: NSEvent,
    actionContext resolvedActionContext: ActionContextSnapshot,
    firstResponder: NSResponder?,
    focusedWindowID: String?,
    windowHasModalSurface: Bool
  ) -> ShortcutRouteContext {
    var actionContext = resolvedActionContext
    actionContext.focusedWindowID = focusedWindowID
    let firstResponderIsNativeTextInput = FocusResponderAdapter.isNativeTextInput(firstResponder)
    let firstResponderIsComposer = FocusResponderAdapter.isComposerTextInput(firstResponder)
    let firstResponderIsInPanel = FocusResponderAdapter.isInPanel(firstResponder)
    actionContext.panelHasKeyboard = firstResponderIsInPanel
    let modalState: ShortcutModalState =
      actionContext.modalState == nil && !windowHasModalSurface ? .inactive : .active
    let paletteOpen = CommandPaletteKeyboardInput.owns(event.window)
    let owner = currentOwner(
      actionContext: actionContext,
      firstResponderIsComposer: firstResponderIsComposer,
      firstResponderIsNativeTextInput: firstResponderIsNativeTextInput,
      firstResponderIsInPanel: firstResponderIsInPanel,
      modalActive: modalState == .active,
      paletteOpen: paletteOpen
    )
    actionContext = actionContext.clearingKeyboardOwner(unless: owner)
    actionContext.composerFocused = owner == .composer
    updateFocusPresentation(owner: owner, actionContext: actionContext, skippingUnchanged: true)

    return ShortcutRouteContext(
      activeContexts: AppShellRouteContextProvider.activeContextsForCoordinator(
        actionContext,
        composerFocused: owner == .composer
      ),
      modalState: modalState,
      commandPaletteOpen: paletteOpen,
      composerFocused: owner == .composer,
      nativeTextInputFocused: owner == .nativeTextInput
        || CommandPaletteKeyboardInput.hasActiveEditor(in: event.window),
      firstResponderHasMarkedText: ShortcutEventAdapter.responderHasMarkedText(firstResponder),
      paneKeyboardFocused: owner == .terminal || owner == .pane,
      terminalFocused: owner == .terminal,
      actionContext: actionContext
    )
  }
}

extension FocusTransitionCoordinator {
  private func applyRestore(
    _ snapshot: FocusSnapshot,
    recordsDiagnostics: Bool
  ) -> FocusRestorationResult {
    switch snapshot.capturedOwner {
    case .nativeTextInput:
      return restoreNativeTextInput(snapshot)
    case .panel:
      return restoreCapturedResponder(
        snapshot,
        owner: .panel,
        staleDiagnosticCode: "panel_restore_stale_responder",
        rejectedDiagnosticCode: "panel_restore_rejected"
      )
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
      return restorePane(
        paneID, owner: snapshot.capturedOwner, actionContext: snapshot.actionContext,
        dispatcher: recordsDiagnostics
          ? dispatchPaneFocus : dispatchPaneFocusWithoutDiagnostics ?? dispatchPaneFocus,
        realizedDiagnosticCode: nil)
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
      FocusResponderAdapter.window(containing: responder) === window
    else {
      return restoreFallbackPane(
        snapshot,
        diagnosticCode: staleDiagnosticCode
      )
    }

    let authorizedResult = restoredPaneID.flatMap { restorePaneResponder($0, responder, window) }
    let accepted = authorizedResult ?? window.makeFirstResponder(responder)
    let succeeded =
      accepted
      && (window.firstResponder === responder
        || (responder as? NSControl)?.currentEditor() === window.firstResponder
          && window.firstResponder != nil)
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
    return restorePane(
      paneID, owner: paneOwner(for: paneID, in: snapshot.actionContext),
      actionContext: snapshot.actionContext, dispatcher: dispatchPaneFocus,
      realizedDiagnosticCode: diagnosticCode)
  }

  private func restorePane(
    _ paneID: PaneContentID,
    owner: FocusTransitionOwner,
    actionContext: ActionContextSnapshot,
    dispatcher: PaneFocusDispatcher,
    realizedDiagnosticCode: String?
  ) -> FocusRestorationResult {
    updateFocusPresentation(paneID: paneID, owner: owner, actionContext: actionContext)
    let result = dispatcher(paneID, actionContext)
    // The captured pane closed while focus was away, e.g. Close Pane from the palette.
    // Its tab's current pane takes the keyboard instead of leaving it with the window.
    if !result.succeeded, let current = currentActionContext(actionContext),
      let replacement = current.selectedPane?.id, replacement != paneID
    {
      var restored = restorePane(
        replacement, owner: paneOwner(for: replacement, in: current), actionContext: current,
        dispatcher: dispatcher, realizedDiagnosticCode: realizedDiagnosticCode)
      restored.replacementContext = restored.replacementContext ?? current
      return restored
    }
    let realized = result.succeeded && isPaneFocusRealized(paneID, actionContext)
    if result.succeeded && !realized {
      pendingPaneFocus = PendingPaneFocus(paneID: paneID, owner: owner, actionContext: actionContext)
    }
    return FocusRestorationResult(
      succeeded: realized,
      restoredOwner: realized ? owner : .none,
      restoredPaneID: realized ? paneID : nil,
      diagnosticCode: realized
        ? realizedDiagnosticCode
        : result.succeeded ? "pane_focus_realization_pending" : "pane_focus_restore_failed"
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
    case .commandPalette, .composer, .nativeTextInput, .panel, .modal, .none:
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
    actionContext: ActionContextSnapshot,
    skippingUnchanged: Bool = false
  ) {
    updateFocusPresentation(
      paneID: actionContext.keyboardOwnerPane?.id,
      owner: owner,
      actionContext: actionContext,
      skippingUnchanged: skippingUnchanged
    )
  }

  private func updateFocusPresentation(
    paneID: PaneContentID?,
    owner: FocusTransitionOwner,
    actionContext: ActionContextSnapshot,
    skippingUnchanged: Bool = false
  ) {
    let presentedPaneID: PaneContentID?
    switch owner {
    case .terminal, .pane:
      presentedPaneID = paneID
    case .commandPalette, .composer, .nativeTextInput, .panel, .modal, .none:
      presentedPaneID = nil
    }
    // Typing re-derives the same owner on every key; presenting it again would only repeat the
    // same claim. Anything that moved focus since (a revision bump) presents again.
    let key = PresentationKey(
      paneID: presentedPaneID, tabID: actionContext.workspaceTab?.id, revision: focusRevision)
    if skippingUnchanged, key == lastPresentationKey { return }
    lastPresentationKey = key
    focusPresentationUpdater(presentedPaneID, actionContext)
  }

  private func currentOwner(
    actionContext: ActionContextSnapshot,
    firstResponderIsComposer: Bool,
    firstResponderIsNativeTextInput: Bool,
    firstResponderIsInPanel: Bool,
    modalActive: Bool,
    paletteOpen: Bool? = nil
  ) -> FocusTransitionOwner {
    if paletteOpen ?? diagnostics.commandPaletteOpen() {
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
    if firstResponderIsInPanel {
      return .panel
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

  private struct FocusRestorationState {
    let snapshot: FocusSnapshot
    let claimingOwner: FocusTransitionOwner
    let captureRevision: Int
    let recordsDiagnostics: Bool
  }

  private struct PresentationKey: Equatable {
    let paneID: PaneContentID?
    let tabID: WorkspaceTabID?
    let revision: Int
  }

  private struct PendingPaneFocus {
    let paneID: PaneContentID
    let owner: FocusTransitionOwner
    let actionContext: ActionContextSnapshot
  }
}

extension ActionContextSnapshot {
  fileprivate func clearingKeyboardOwner(
    unless owner: FocusTransitionOwner
  ) -> ActionContextSnapshot {
    switch owner {
    case .terminal, .pane:
      return self
    case .commandPalette, .composer, .nativeTextInput, .panel, .modal, .none:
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
