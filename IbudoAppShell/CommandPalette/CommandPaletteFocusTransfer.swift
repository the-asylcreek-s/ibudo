import IbudoCommands
import IbudoCore

public struct CommandPaletteFocusTransferClaim: Sendable, Equatable {
  public let context: ActionContextSnapshot
  fileprivate let id: Int
}

@MainActor
final class CommandPaletteFocusTransferLifecycle {
  private struct Transfer {
    let context: ActionContextSnapshot
    let handle: FocusRestorationHandle?
  }

  private let focusCoordinator: FocusTransitionCoordinator?
  private let restoreFocus: @MainActor (ActionContextSnapshot) -> Void
  private var nextID = 0
  private var pending: (id: Int, transfer: Transfer)?
  private var claimed: [Int: Transfer] = [:]

  init(
    focusCoordinator: FocusTransitionCoordinator?,
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void
  ) {
    self.focusCoordinator = focusCoordinator
    self.restoreFocus = restoreFocus
  }

  func transfer(
    context: ActionContextSnapshot,
    handle: FocusRestorationHandle?
  ) {
    cancelAll(reason: .commandPaletteActionCompleted)
    pending = (
      id: nextID,
      transfer: Transfer(context: context, handle: handle)
    )
    nextID += 1
  }

  func claim() -> CommandPaletteFocusTransferClaim? {
    guard let pending else { return nil }
    self.pending = nil
    claimed[pending.id] = pending.transfer
    return CommandPaletteFocusTransferClaim(
      context: pending.transfer.context,
      id: pending.id
    )
  }

  func finish(
    _ claim: CommandPaletteFocusTransferClaim,
    reason: FocusTransitionReason
  ) -> Bool {
    guard let transfer = claimed.removeValue(forKey: claim.id) else {
      return false
    }
    guard let handle = transfer.handle, let focusCoordinator else {
      restoreFocus(transfer.context)
      return true
    }
    return focusCoordinator.finishRestorableFocusClaim(handle, reason: reason)
  }

  func cancel(
    _ claim: CommandPaletteFocusTransferClaim,
    reason: FocusTransitionReason
  ) -> Bool {
    guard let transfer = claimed.removeValue(forKey: claim.id) else {
      return false
    }
    cancel(transfer, reason: reason)
    return true
  }

  func cancelAll(reason: FocusTransitionReason) {
    if let pending {
      cancel(pending.transfer, reason: reason)
      self.pending = nil
    }
    let transfers = Array(claimed.values)
    claimed.removeAll()
    transfers.forEach { cancel($0, reason: reason) }
  }

  private func cancel(
    _ transfer: Transfer,
    reason: FocusTransitionReason
  ) {
    guard let handle = transfer.handle else { return }
    focusCoordinator?.cancelRestorableFocusClaim(handle, reason: reason)
  }
}

@MainActor
extension CommandPaletteController {
  public func claimTransferredFocus() -> CommandPaletteFocusTransferClaim? {
    focusTransferLifecycle.claim()
  }

  @discardableResult
  public func finishTransferredFocus(
    _ claim: CommandPaletteFocusTransferClaim
  ) -> Bool {
    focusTransferLifecycle.finish(
      claim,
      reason: .commandPaletteActionCompleted
    )
  }

  @discardableResult
  public func cancelTransferredFocus(
    _ claim: CommandPaletteFocusTransferClaim
  ) -> Bool {
    focusTransferLifecycle.cancel(
      claim,
      reason: .commandPaletteActionCompleted
    )
  }

  public func cancelTransferredFocus() {
    focusTransferLifecycle.cancelAll(reason: .commandPaletteActionCompleted)
  }

  func completeSuccessfulDispatchFocus(
    request: ActionRequest,
    context: ActionContextSnapshot,
    handle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool
  ) {
    guard !focusWasRestoredBeforeDispatch else { return }
    guard transfersFocusAfterSuccessfulDispatch(request) else {
      restoreCapturedFocus(
        context: context,
        handle: handle,
        reason: .commandPaletteActionCompleted
      )
      return
    }
    focusTransferLifecycle.transfer(context: context, handle: handle)
  }

  func restoreFocusAfterFailedTransferDispatch(
    request: ActionRequest,
    context: ActionContextSnapshot,
    handle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool
  ) -> Bool {
    guard transfersFocusAfterSuccessfulDispatch(request) else {
      return false
    }
    if !focusWasRestoredBeforeDispatch {
      restoreCapturedFocus(
        context: context,
        handle: handle,
        reason: .commandPaletteActionCompleted
      )
    }
    return true
  }
}
