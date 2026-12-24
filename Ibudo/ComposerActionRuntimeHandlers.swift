import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
private final class ComposerFocusRestorations: @unchecked Sendable {
  private var handlesByTabID: [WorkspaceTabID: FocusRestorationHandle] = [:]

  func replace(_ handle: FocusRestorationHandle, for tabID: WorkspaceTabID) {
    handlesByTabID[tabID] = handle
  }

  func clear(for tabID: WorkspaceTabID) {
    handlesByTabID[tabID] = nil
  }

  func take(for tabID: WorkspaceTabID) -> FocusRestorationHandle? {
    handlesByTabID.removeValue(forKey: tabID)
  }
}

@MainActor
extension ComposerActionHandlers {
  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    storeProviderForTabID: @escaping @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    refreshActionProjection: @escaping @MainActor () -> Void,
    notifySendFailure: @escaping @MainActor (String) -> Void = presentSendFailure,
    commentObserver: @escaping @MainActor () -> ComposerCommentObserver? = { nil },
    restoreComposerFocus: (@MainActor @Sendable (WorkspaceTabID) -> Void)? = nil,
    claimComposerFocus:
      @escaping @MainActor (
        WorkspaceTabID,
        ActionContextSnapshot,
        FocusTransitionReason
      ) -> FocusRestorationHandle?,
    finishComposerFocusRestoration:
      @escaping @MainActor (
        WorkspaceTabID,
        FocusRestorationHandle,
        FocusTransitionReason
      ) -> Bool,
    focusPaneKeyboardOwner:
      @escaping @MainActor (
        WorkspaceTabID,
        PaneContentID,
        ActionContextSnapshot,
        FocusTransitionReason
      ) -> ActionDispatchResult,
    copyToPasteboard: @escaping @Sendable (String) -> Bool = { text in
      NSPasteboard.general.replaceContents(withText: text)
    },
    composerHoldsKeyboard: @escaping @MainActor () -> Bool = {
      FocusResponderAdapter.isComposerTextInput(NSApp.keyWindow?.firstResponder)
    }
  ) -> ComposerActionHandlers {
    let focusRestorations = ComposerFocusRestorations()
    let clearDeliveredDraft: @Sendable (WorkspaceTabID, ComposerDraft, Bool) -> ComposerActionUpdateResult = {
      tabID, submittedDraft, acknowledged in
      mainActorResult(fallback: offMainMutationResult()) {
        let store = storeProviderForTabID(tabID)
        let result: ComposerActionUpdateResult
        if let observer = commentObserver() {
          result = clearSharedDraft(
            submittedDraft, tabID: tabID, store: store, observer: observer, afterPaste: true)
        } else if acknowledged, let store, let current = state(for: tabID, in: store)?.draft {
          result = mutationResult(store.clearComposerDraftBody(
            matchingSubmittedBody: submittedDraft.bodyText, forSubmittedTabID: tabID))
          store.projectComposerSourceComments(
            current.sourceComments.filter { !submittedDraft.sourceComments.contains($0) }, for: tabID)
        } else {
          result = mutationResult(
            store?.clearComposerDraft(matchingSubmittedDraft: submittedDraft, forSubmittedTabID: tabID))
        }
        refreshIfUpdated(result, refreshActionProjection)
        return result
      }
    }
    return ComposerActionHandlers(
      selectedStateForContext: { context in
        mainActorResult(fallback: nil) {
          guard var state = selectedState(
            in: resolvedStore(
              storeProvider,
              storeProviderForContext: storeProviderForContext,
              context: context
            ),
            context: context
          ) else { return nil }
          state.commentsReady = commentObserver()?.hasListedComments(for: state.workspaceTabID) ?? true
          return state
        }
      },
      stateForWorkspaceTabID: { tabID in
        mainActorResult(fallback: nil) {
          guard let store = storeProviderForTabID(tabID) else {
            return nil
          }
          return state(for: tabID, in: store)
        }
      },
      updatePresentation: { tabID, presentation in
        mainActorResult(fallback: offMainMutationResult()) {
          let result = mutationResult(
            storeProviderForTabID(tabID)?.updateComposerPresentation(presentation, for: tabID)
          )
          refreshIfUpdated(result, refreshActionProjection)
          return result
        }
      },
      updateDraft: { tabID, text in
        mainActorResult(fallback: offMainMutationResult()) {
          mutationResult(
            updateNativeWorkspaceTabComposerDraft(
              text, tabID: tabID, store: storeProviderForTabID(tabID),
              refresh: refreshActionProjection
            ))
        }
      },
      clearDraft: { tabID in
        mainActorResult(fallback: offMainMutationResult()) {
          let store = storeProviderForTabID(tabID)
          let result: ComposerActionUpdateResult
          if let observer = commentObserver(),
            let draft = store?.tabs.first(where: { $0.id == tabID })?.composerState.composerDraft
          {
            result = clearSharedDraft(draft, tabID: tabID, store: store, observer: observer, afterPaste: false)
          } else {
            result = mutationResult(store?.clearComposerDraft(for: tabID))
          }
          refreshIfUpdated(result, refreshActionProjection)
          return result
        }
      },
      clearSubmittedDraft: { clearDeliveredDraft($0, $1, false) },
      clearAcknowledgedDraft: { clearDeliveredDraft($0, $1, true) },
      startDelivery: { submission, completion in
        mainActorResult(fallback: .unavailable(.missingRuntime)) {
          guard commentObserver()?.isRemoving(from: submission.workspaceTabID) != true else {
            return .unavailable(.commentRemovalPending)
          }
          @MainActor func resolve(_ result: TerminalPasteDeliveryResult) -> ComposerSendDeliveryResult {
            let delivery = composerDeliveryResult(from: result)
            recordComposerSendTrace(
              delivery, submission: submission, runtimeTraceRecorder: runtimeTraceRecorder)
            if case .delivered = delivery,
              let store = storeProviderForTabID(submission.workspaceTabID),
              store.selectedTabID == submission.workspaceTabID,
              store.composerTargetAvailability(for: submission.workspaceTabID).target?.paneContentID
                == submission.target.paneContentID
            {
              restoreFocusIfRunning(
                submission.target.paneContentID, in: submission.workspaceTabID, store: store,
                terminalRuntimeRegistry: terminalRuntimeRegistry, focusPaneKeyboardOwner: focusPaneKeyboardOwner)
            }
            return delivery
          }
          let immediate = terminalRuntimeRegistry.pasteText(
            submission.renderedText, to: submission.target.paneContentID,
            onTimeout: {
              let tabID = submission.workspaceTabID
              guard let store = storeProviderForTabID(tabID),
                var presentation = state(for: tabID, in: store)?.presentation,
                presentation.sendPending
              else { return }
              presentation.sendError = .deliveryFailed(diagnosticCode: .terminalPasteOutcomeUnknown)
              refreshIfUpdated(
                mutationResult(store.updateComposerPresentation(presentation, for: tabID)),
                refreshActionProjection)
            },
            acknowledge: { completion(resolve($0)) })
          guard let immediate else { return nil }
          return resolve(immediate)
        }
      },
      copyToPasteboard: { text in
        mainActorResult(fallback: false) { copyToPasteboard(text) }
      },
      onSendFailure: { context, result in
        mainActorResult(fallback: ()) {
          reportHiddenSendFailure(result, state: selectedState(
            in: resolvedStore(storeProvider, storeProviderForContext: storeProviderForContext, context: context),
            context: context), notify: notifySendFailure)
        }
      },
      onToggleOpened: { state, context in
        mainActorResult(fallback: ()) {
          guard let store = storeProviderForTabID(state.workspaceTabID),
            var presentation = store.tabs.first(where: { $0.id == state.workspaceTabID })?
              .composerState.presentation
          else {
            return
          }
          if let handle = claimComposerFocus(state.workspaceTabID, context, .composerAction) {
            focusRestorations.replace(handle, for: state.workspaceTabID)
          } else {
            focusRestorations.clear(for: state.workspaceTabID)
          }
          presentation.focusRequestNonce += 1
          if case .updated = store.updateComposerPresentation(
            presentation,
            for: state.workspaceTabID
          ) {
            refreshActionProjection()
          }
        }
      },
      onToggleHidden: { state, _ in
        mainActorResult(fallback: ()) {
          if let restoreComposerFocus {
            restoreComposerFocus(state.workspaceTabID)
            return
          }
          if let handle = focusRestorations.take(for: state.workspaceTabID) {
            let restored = finishComposerFocusRestoration(
              state.workspaceTabID, handle, .composerAction)
            // A superseded claim means focus moved after the composer opened. Only a composer
            // that holds the keyboard again loses it by hiding, so only then does its target take it.
            guard !restored, composerHoldsKeyboard() else { return }
          }
          guard case .available(let target) = state.targetAvailability,
            let store = storeProviderForTabID(state.workspaceTabID)
          else {
            return
          }
          restoreFocusIfRunning(
            target.paneContentID,
            in: state.workspaceTabID,
            store: store,
            terminalRuntimeRegistry: terminalRuntimeRegistry,
            focusPaneKeyboardOwner: focusPaneKeyboardOwner
          )
        }
      }
    )
  }

  static func handleSendAvailabilityRejection(
    request: ActionRequest,
    context: ActionContextSnapshot,
    unavailable: ActionUnavailable,
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    refreshActionProjection: @escaping @MainActor () -> Void,
    notifySendFailure: @escaping @MainActor (String) -> Void = presentSendFailure
  ) {
    guard request.id == "composer.send" else {
      return
    }
    let store = resolvedStore(
      storeProvider,
      storeProviderForContext: storeProviderForContext,
      context: context
    )
    let state = selectedState(in: store, context: context)
    reportHiddenSendFailure(.unavailable(unavailable), state: state, notify: notifySendFailure)
    if let runtimeTraceRecorder {
      recordComposerSendUnavailableTrace(
        unavailable,
        state: state,
        runtimeTraceRecorder: runtimeTraceRecorder
      )
    }
    guard let store,
      let state,
      let sendError = inlineSendError(for: unavailable)
    else {
      return
    }
    var presentation = state.presentation
    presentation.sendError = sendError
    if case .updated = store.updateComposerPresentation(presentation, for: state.workspaceTabID) {
      refreshActionProjection()
    }
  }

  static func reportHiddenSendFailure(
    _ result: ActionDispatchResult, state: ComposerActionState?, notify: (String) -> Void
  ) {
    guard state?.presentation.isVisible != true else { return }
    let code: String
    switch result {
    case .unavailable(let reason): code = reason.diagnosticCode
    case .failed(let failure): code = failure.diagnostic.diagnosticCode
    default: return
    }
    let message: String
    switch code {
    case "composer_empty_draft": message = "The composer draft is empty."
    case "no_workspace_tab": message = "The workspace tab is no longer available."
    case "no_terminal_like_target", "stale_terminal_like_target":
      message = "Focus an available terminal or SSH pane, then try again. Your draft has been kept."
    case "composer_comment_removal_pending":
      message = "Composer comment removal is still in progress."
    case ComposerSendDiagnosticCode.commentsLoading.rawValue:
      message = "Composer comments are still loading."
    case ComposerSendDiagnosticCode.sendPending.rawValue:
      return
    case "terminal_paste_not_running", "missing_composer_runtime", "terminal_paste_unsupported",
      ComposerSendDiagnosticCode.terminalPasteAcknowledgementUnavailable.rawValue:
      message = "The paste target is not ready. Your draft has been kept."
    case ComposerSendDiagnosticCode.terminalPasteOutcomeUnknown.rawValue,
      ComposerSendDiagnosticCode.terminalPasteTooLarge.rawValue:
      message = composerDiagnosticCode(code).pasteFailureMessage
    default: message = "Paste could not be completed. Your draft has been kept. Check the terminal before retrying."
    }
    notify(message)
  }

  static func presentSendFailure(_ message: String) {
    Task { @MainActor in
      await ImagePasteNotificationService.shared.notifyComposerFailure(message: message)
    }
  }

  static func presentCommentRemovalFailure(_ message: String) {
    Task { @MainActor in
      await ImagePasteNotificationService.shared.notifyComposerFailure(
        title: "Composer comments not removed yet", message: message)
    }
  }

  private static func selectedState(
    in store: WorkspaceTabStore?,
    context: ActionContextSnapshot
  ) -> ComposerActionState? {
    guard let store else {
      return nil
    }
    if let tabID = context.workspaceTab?.id {
      return state(for: tabID, in: store)
    }

    guard let tabID = store.selectedTab?.id,
      let projection = store.selectedTabComposerProjection
    else {
      return nil
    }
    return ComposerActionState(
      workspaceTabID: tabID,
      draft: projection.composerDraft,
      presentation: projection.presentation,
      targetAvailability: projection.targetAvailability
    )
  }

  private static func resolvedStore(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    context: ActionContextSnapshot
  ) -> WorkspaceTabStore? {
    if context.workspaceTab?.id != nil, let storeProviderForContext {
      return storeProviderForContext(context)
    }
    return storeProviderForContext?(context) ?? storeProvider()
  }

  private static func state(
    for tabID: WorkspaceTabID,
    in store: WorkspaceTabStore
  ) -> ComposerActionState? {
    guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
      return nil
    }
    return ComposerActionState(
      workspaceTabID: tabID,
      draft: tab.composerState.composerDraft,
      presentation: tab.composerState.presentation,
      targetAvailability: store.composerTargetAvailability(for: tabID)
    )
  }

  private static func clearSharedDraft(
    _ draft: ComposerDraft, tabID: WorkspaceTabID, store: WorkspaceTabStore?,
    observer: ComposerCommentObserver, afterPaste: Bool
  ) -> ComposerActionUpdateResult {
    let result = mutationResult(store?.clearComposerDraftBody(
      matchingSubmittedBody: draft.bodyText, forSubmittedTabID: tabID))
    if case .updated = result {
      observer.remove(draft.sourceComments.map(\.id), tabID: tabID, afterPaste: afterPaste)
    }
    return result
  }

  private static func mutationResult(_ result: WorkspaceTabComposerMutationResult?)
    -> ComposerActionUpdateResult
  {
    switch result {
    case .updated:
      .updated
    case .tabNotFound, nil:
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: ComposerTargetUnavailableReason.noWorkspaceTab.rawValue
        ))
    case .commentNotFound, .invalidComment:
      .unavailable(
        ActionUnavailable(
          reason: "Composer source comment could not be updated.",
          diagnosticCode: "composer_comment_mutation_rejected"
        ))
    }
  }

  nonisolated private static func offMainMutationResult() -> ComposerActionUpdateResult {
    .unavailable(offMainRuntimeUnavailable())
  }

  nonisolated private static func offMainRuntimeUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Composer runtime is only available on the main actor.",
      diagnosticCode: ComposerSendDiagnosticCode.missingRuntime.rawValue
    )
  }

  private static func refreshIfUpdated(
    _ result: ComposerActionUpdateResult,
    _ refresh: @MainActor () -> Void
  ) {
    if case .updated = result {
      refresh()
    }
  }

  private static func composerDeliveryResult(
    from result: TerminalPasteDeliveryResult
  ) -> ComposerSendDeliveryResult {
    switch result {
    case .delivered, .deliveredWithPasteboardRestoreFailure:
      .delivered
    case .unavailable(_, _, let diagnosticCode):
      .unavailable(composerDiagnosticCode(diagnosticCode))
    case .failed(_, _, let diagnosticCode):
      .failed(composerDiagnosticCode(diagnosticCode))
    }
  }

  private static func composerDiagnosticCode(_ rawValue: String) -> ComposerSendDiagnosticCode {
    ComposerSendDiagnosticCode(rawValue: rawValue) ?? .missingRuntime
  }

  private static func inlineSendError(for unavailable: ActionUnavailable)
    -> ComposerSendErrorState?
  {
    if let reason = ComposerTargetUnavailableReason(rawValue: unavailable.diagnosticCode) {
      return .targetUnavailable(reason)
    }
    guard let diagnosticCode = ComposerSendDiagnosticCode(rawValue: unavailable.diagnosticCode),
      diagnosticCode != .commentsLoading, diagnosticCode != .sendPending
    else {
      return nil
    }
    return .deliveryUnavailable(diagnosticCode: diagnosticCode)
  }

  private static func restoreFocusIfRunning(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    focusPaneKeyboardOwner:
      @MainActor (
        WorkspaceTabID,
        PaneContentID,
        ActionContextSnapshot,
        FocusTransitionReason
      ) -> ActionDispatchResult
  ) {
    guard
      store.tabs.first(where: { $0.id == tabID })?.paneContents.contains(where: {
        $0.id == paneID
      }) == true
    else {
      return
    }
    guard terminalRuntimeRegistry.isRunning(paneID) else {
      return
    }
    _ = focusPaneKeyboardOwner(
      tabID,
      paneID,
      store.actionContext(tabID: tabID),
      .paneFocusAction
    )
  }

  private static func recordComposerSendTrace(
    _ result: ComposerSendDeliveryResult,
    submission: ComposerSendSubmission,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "composer.send",
      category: .action,
      attributes: [
        "action.id": .string("composer.send"),
        "workspace_tab.id": .string(submission.workspaceTabID.rawValue),
        "target.pane_content_id": .string(submission.target.paneContentID.rawValue),
        "target.pane_kind": .string(submission.target.paneKind.rawValue),
        "target.label_class": .string(targetLabelClass(submission.target.displayName)),
        "comment.count": .number(boundedCommentCount(submission.submittedDraft)),
      ]
    )
    span.finish(
      status: traceStatus(for: result),
      attributes: traceAttributes(for: result)
    )
  }

  private static func recordComposerSendUnavailableTrace(
    _ unavailable: ActionUnavailable,
    state: ComposerActionState?,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string("composer.send")
    ]
    if let state {
      attributes["workspace_tab.id"] = .string(state.workspaceTabID.rawValue)
      attributes["comment.count"] = .number(boundedCommentCount(state.draft))
    }
    let span = runtimeTraceRecorder.startSpan(
      name: "composer.send",
      category: .action,
      attributes: attributes
    )
    span.finish(
      status: .failed,
      attributes: [
        "result": .string("unavailable"),
        "diagnostic.code": .string(unavailable.diagnosticCode),
      ]
    )
  }

  private static func traceStatus(for result: ComposerSendDeliveryResult) -> RuntimeTraceStatus {
    switch result {
    case .delivered:
      .succeeded
    case .unavailable, .failed:
      .failed
    }
  }

  private static func traceAttributes(for result: ComposerSendDeliveryResult)
    -> [String: RuntimeTraceAttributeValue]
  {
    switch result {
    case .delivered:
      ["result": .string("succeeded")]
    case .unavailable(let diagnosticCode):
      ["result": .string("unavailable"), "diagnostic.code": .string(diagnosticCode.rawValue)]
    case .failed(let diagnosticCode):
      ["result": .string("failed"), "diagnostic.code": .string(diagnosticCode.rawValue)]
    }
  }

  private static func targetLabelClass(_ label: String) -> String {
    label.isEmpty ? "empty" : "present"
  }

  private static func boundedCommentCount(_ draft: ComposerDraft) -> Double {
    Double(min(draft.sourceComments.count, 1_000_000))
  }

  nonisolated private static func mainActorResult<Result: Sendable>(
    fallback: @autoclosure () -> Result,
    _ operation: @MainActor () -> Result
  ) -> Result {
    guard Thread.isMainThread else {
      return fallback()
    }
    return MainActor.assumeIsolated(operation)
  }
}
