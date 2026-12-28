import IbudoCommands
import IbudoCore

@MainActor
final class CommandPaletteDynamicConfirmationRetry {
  private enum State: Equatable {
    case unconsumed
    case enteredDispatch
    case cancelled
  }

  private let prompt: ActionConfirmationPrompt
  private let request: ActionRequest
  private let context: ActionContextSnapshot
  private let cancel:
    @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Void
  private var state = State.unconsumed

  init(
    prompt: ActionConfirmationPrompt,
    request: ActionRequest,
    context: ActionContextSnapshot,
    cancel:
      @escaping @MainActor (
        ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot
      ) -> Void
  ) {
    self.prompt = prompt
    self.request = request
    self.context = context
    self.cancel = cancel
  }

  func enterDispatch() -> Bool {
    guard state == .unconsumed else { return false }
    state = .enteredDispatch
    return true
  }

  func cancelIfUnconsumed() {
    guard state == .unconsumed else { return }
    state = .cancelled
    cancel(prompt, request, context)
  }
}

@MainActor
extension CommandPaletteController {
  func waitForPendingDispatchForTesting() async {
    guard pendingDispatchCount > 0 else { return }
    await withCheckedContinuation { pendingDispatchWaiters.append($0) }
  }

  func dispatchDidFinish() {
    pendingDispatchCount -= 1
    guard pendingDispatchCount == 0 else { return }
    releaseHeldScope()
    let waiters = pendingDispatchWaiters
    pendingDispatchWaiters.removeAll()
    waiters.forEach { $0.resume() }
  }

  /// For a result the palette no longer waits for: the action left its workspace or tab, as a switch
  /// or a new tab does, or the palette was opened again while it ran. What is shown stays as it is,
  /// but the use counts and the user is still told about a failure.
  func settleStaleResult(
    _ result: ActionDispatchResult, of request: ActionRequest, sourceRow: RootSearchRow?
  ) {
    if case .succeeded(let receipt) = result {
      recordUsageIfNeeded(receipt.actionID, sourceRow: sourceRow)
    } else {
      reportFailure(result, of: request)
    }
  }

  func reportFailure(_ result: ActionDispatchResult, of request: ActionRequest) {
    switch result {
    case .unavailable(let refusal) where !refusal.isAlreadyTold:
      reportRefusal(of: request, refusal.reason, refusal.diagnosticCode)
    case .failed(let failure) where !failure.isAlreadyTold:
      reportRefusal(of: request, failure.message, failure.diagnostic.diagnosticCode)
    default: break
    }
  }

  func makeDynamicConfirmationRetry(
    prompt: ActionConfirmationPrompt,
    request: ActionRequest,
    context: ActionContextSnapshot
  ) -> CommandPaletteDynamicConfirmationRetry {
    CommandPaletteDynamicConfirmationRetry(
      prompt: prompt,
      request: request,
      context: context,
      cancel: cancelDynamicConfirmation
    )
  }

  func cancelPendingDynamicConfirmationRetry() {
    pendingDynamicConfirmationRetry?.cancelIfUnconsumed()
    pendingDynamicConfirmationRetry = nil
  }

  func retryAsyncConfirmation(
    _ prompt: ActionConfirmationPrompt,
    request: ActionRequest,
    context: ActionContextSnapshot,
    focusRestorationHandle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool,
    preservedQuery: String,
    preservedSelectedIndex: Int,
    preservedResults: RootSearchResult,
    sourceRow: RootSearchRow?
  ) {
    pendingDispatchCount += 1
    let dispatchSessionGeneration = paletteSessionGeneration
    let focusCoordinator = focusCoordinator
    let retry = makeDynamicConfirmationRetry(
      prompt: prompt,
      request: request,
      context: context
    )
    cancelPendingDynamicConfirmationRetry()
    pendingDynamicConfirmationRetry = retry
    pendingDispatchTask = Task { @MainActor [weak self, retry] in
      defer {
        retry.cancelIfUnconsumed()
        if self?.pendingDynamicConfirmationRetry === retry {
          self?.pendingDynamicConfirmationRetry = nil
        }
      }
      guard let self else {
        if let focusRestorationHandle {
          focusCoordinator?.cancelRestorableFocusClaim(
            focusRestorationHandle,
            reason: .commandPaletteActionCompleted
          )
        }
        return
      }
      defer { dispatchDidFinish() }
      do {
        try Task.checkCancellation()
        guard
          dispatchSessionIsCurrent(
            dispatchSessionGeneration,
            canceling: focusRestorationHandle
          )
        else {
          return
        }
        guard retry.enterDispatch() else { return }
        pendingDispatchTask = nil
        let result = try await dispatchAfterPreflight(
          request,
          context,
          .confirmed(prompt.id)
        )
        guard
          dispatchSessionIsCurrent(
            dispatchSessionGeneration,
            canceling: focusRestorationHandle
          )
        else {
          if let result { settleStaleResult(result, of: request, sourceRow: sourceRow) }
          return
        }
        if let result {
          handleDispatchResult(
            result,
            request: request,
            context: context,
            focusRestorationHandle: focusRestorationHandle,
            focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch,
            preservedQuery: preservedQuery,
            preservedSelectedIndex: preservedSelectedIndex,
            preservedResults: preservedResults,
            sourceRow: sourceRow
          )
        } else {
          restoreCapturedFocus(
            context: context,
            handle: focusRestorationHandle,
            reason: .commandPaletteActionCompleted
          )
        }
      } catch {
        cancelPreservedFocusRestoration(focusRestorationHandle)
        return
      }
    }
  }
}
