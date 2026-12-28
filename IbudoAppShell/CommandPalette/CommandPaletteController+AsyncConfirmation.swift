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
        let result = try await dispatchAfterPreflight(
          request,
          context,
          .confirmed(prompt.id)
        )
        try Task.checkCancellation()
        guard
          dispatchSessionIsCurrent(
            dispatchSessionGeneration,
            canceling: focusRestorationHandle
          )
        else {
          if let result { recordUsage(of: result, sourceRow: sourceRow) }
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
