import Foundation
import IbudoCore

public struct ComposerActionState: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var draft: ComposerDraft
  public var presentation: ComposerPresentationState
  public var targetAvailability: ComposerTargetAvailability
  public var commentsReady = true

  public init(
    workspaceTabID: WorkspaceTabID,
    draft: ComposerDraft,
    presentation: ComposerPresentationState,
    targetAvailability: ComposerTargetAvailability
  ) {
    self.workspaceTabID = workspaceTabID
    self.draft = draft
    self.presentation = presentation
    self.targetAvailability = targetAvailability
  }
}

public struct ComposerSendSubmission: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var submittedDraft: ComposerDraft
  public var renderedText: String
  public var target: ComposerTarget

  public init(
    workspaceTabID: WorkspaceTabID,
    submittedDraft: ComposerDraft,
    renderedText: String,
    target: ComposerTarget
  ) {
    self.workspaceTabID = workspaceTabID
    self.submittedDraft = submittedDraft
    self.renderedText = renderedText
    self.target = target
  }
}

public enum ComposerActionUpdateResult: Equatable, Sendable {
  case updated
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public enum ComposerSendDeliveryResult: Equatable, Sendable {
  case delivered
  case unavailable(ComposerSendDiagnosticCode)
  case failed(ComposerSendDiagnosticCode)
}

public typealias ComposerSendDelivery = @Sendable (
  ComposerSendSubmission, @escaping @Sendable (ComposerSendDeliveryResult) -> Void
) -> ComposerSendDeliveryResult?

public struct ComposerActionHandlers: Sendable {
  public var comments: ComposerCommentActionHandlers = .unavailable
  public let toggleAvailability: ActionAvailabilityEvaluator
  public let toggle: ActionHandler
  public let expandAvailability: ActionAvailabilityEvaluator
  public let expand: ActionHandler
  public let compactAvailability: ActionAvailabilityEvaluator
  public let compact: ActionHandler
  public let sendAvailability: ActionAvailabilityEvaluator
  public let send: ActionHandler
  public let sendAsync: AsyncActionHandler?
  public let copyAvailability: ActionAvailabilityEvaluator
  public let copy: ActionHandler
  public let clearAvailability: ActionAvailabilityEvaluator
  public let clear: ActionHandler
  public let setDraft: ActionHandler

  public init(
    selectedState: @escaping @Sendable () -> ComposerActionState?,
    stateForWorkspaceTabID:
      (@Sendable (WorkspaceTabID) -> ComposerActionState?)? = nil,
    updatePresentation:
      @escaping @Sendable (WorkspaceTabID, ComposerPresentationState) ->
      ComposerActionUpdateResult,
    clearDraft: @escaping @Sendable (WorkspaceTabID) -> ComposerActionUpdateResult,
    clearSubmittedDraft:
      @escaping @Sendable (WorkspaceTabID, ComposerDraft) ->
      ComposerActionUpdateResult,
    deliver: @escaping @Sendable (ComposerSendSubmission) -> ComposerSendDeliveryResult,
    copyToPasteboard: @escaping @Sendable (String) -> Bool = { _ in false },
    onSendFailure: @escaping @Sendable (ActionContextSnapshot, ActionDispatchResult) -> Void = { _, _ in },
    onToggleOpened: @escaping @Sendable (ComposerActionState, ActionContextSnapshot) -> Void = {
      _, _ in
    },
    onToggleHidden: @escaping @Sendable (ComposerActionState, ActionContextSnapshot) -> Void = {
      _, _ in
    }
  ) {
    self.init(
      selectedStateForContext: { _ in selectedState() },
      stateForWorkspaceTabID: stateForWorkspaceTabID,
      updatePresentation: updatePresentation,
      clearDraft: clearDraft,
      clearSubmittedDraft: clearSubmittedDraft,
      deliver: deliver,
      copyToPasteboard: copyToPasteboard,
      onSendFailure: onSendFailure,
      onToggleOpened: onToggleOpened,
      onToggleHidden: onToggleHidden
    )
  }

  public init(
    selectedStateForContext: @escaping @Sendable (ActionContextSnapshot) -> ComposerActionState?,
    stateForWorkspaceTabID:
      (@Sendable (WorkspaceTabID) -> ComposerActionState?)? = nil,
    updatePresentation:
      @escaping @Sendable (WorkspaceTabID, ComposerPresentationState) ->
      ComposerActionUpdateResult,
    updateDraft: (@Sendable (WorkspaceTabID, String) -> ComposerActionUpdateResult)? = nil,
    clearDraft: @escaping @Sendable (WorkspaceTabID) -> ComposerActionUpdateResult,
    clearSubmittedDraft:
      @escaping @Sendable (WorkspaceTabID, ComposerDraft) ->
      ComposerActionUpdateResult,
    clearAcknowledgedDraft:
      (@Sendable (WorkspaceTabID, ComposerDraft) -> ComposerActionUpdateResult)? = nil,
    deliver: @escaping @Sendable (ComposerSendSubmission) -> ComposerSendDeliveryResult = {
      _ in .unavailable(.missingRuntime)
    },
    startDelivery: ComposerSendDelivery? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Bool = { _ in false },
    onSendFailure: @escaping @Sendable (ActionContextSnapshot, ActionDispatchResult) -> Void = { _, _ in },
    onToggleOpened: @escaping @Sendable (ComposerActionState, ActionContextSnapshot) -> Void = {
      _, _ in
    },
    onToggleHidden: @escaping @Sendable (ComposerActionState, ActionContextSnapshot) -> Void = {
      _, _ in
    }
  ) {
    setDraft = { request, context, _ in
      guard let tabID = context.workspaceTab?.id,
        case .string(let text)? = request.payload["text"],
        request.payload["workspace_tab_id"].map({ $0 == .string(tabID.rawValue) }) ?? true,
        let updateDraft
      else { return .unavailable(Self.noWorkspaceTab()) }
      return Self.dispatchResult(updateDraft(tabID, text), actionID: request.id)
    }
    toggleAvailability = { _, context in
      selectedStateForContext(context) == nil ? .unavailable(Self.noWorkspaceTab()) : .available
    }
    toggle = { request, context, _ in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }

      var presentation = state.presentation
      presentation.isVisible.toggle()
      let result = updatePresentation(state.workspaceTabID, presentation)
      if case .updated = result {
        if presentation.isVisible {
          onToggleOpened(state, context)
        } else {
          onToggleHidden(state, context)
        }
      }
      return Self.dispatchResult(result, actionID: request.id)
    }

    expandAvailability = { _, context in
      Self.composerScopedAvailability(selectedStateForContext(context))
    }
    expand = { request, context, _ in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }

      var presentation = state.presentation
      presentation.drawerState = .expanded
      return Self.dispatchResult(
        updatePresentation(state.workspaceTabID, presentation),
        actionID: request.id
      )
    }

    compactAvailability = { _, context in
      Self.composerScopedAvailability(selectedStateForContext(context))
    }
    compact = { request, context, _ in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }

      var presentation = state.presentation
      presentation.drawerState = .compact
      return Self.dispatchResult(
        updatePresentation(state.workspaceTabID, presentation),
        actionID: request.id
      )
    }

    copyAvailability = { _, context in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }
      return state.draft.hasAuthorContent ? .available : .unavailable(Self.emptyDraft())
    }
    copy = { request, context, _ in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }
      guard state.draft.hasAuthorContent else {
        return .unavailable(Self.emptyDraft())
      }
      guard copyToPasteboard(state.draft.renderableText) else {
        return .failed(
          Self.failure(request.id, "Composer could not be copied.", "composer_copy_failed"))
      }
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }

    clearAvailability = copyAvailability
    clear = { request, context, _ in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }
      guard state.draft.hasAuthorContent else { return .unavailable(Self.emptyDraft()) }

      return Self.dispatchResult(
        clearDraft(state.workspaceTabID),
        actionID: request.id
      )
    }

    sendAvailability = { _, context in Self.sendAvailability(for: selectedStateForContext(context))
    }
    let finishDelivery: @Sendable (
      ComposerSendDeliveryResult, ComposerSendSubmission, ActionRequest, ActionContextSnapshot,
      @Sendable (WorkspaceTabID, ComposerDraft) -> ComposerActionUpdateResult
    ) -> ActionDispatchResult = { delivery, submission, request, context, clearDraft in
      let tabID = submission.workspaceTabID
      switch delivery {
      case .delivered:
        let update = clearDraft(tabID, submission.submittedDraft)
        guard case .updated = update else {
          if let state = stateForWorkspaceTabID?(tabID), state.presentation.sendPending {
            var presentation = state.presentation
            presentation.sendPending = false
            _ = updatePresentation(tabID, presentation)
          }
          return Self.dispatchResult(update, actionID: request.id)
        }
      default:
        break
      }

      guard let currentState = Self.currentState(
        for: tabID, context: context, stateForWorkspaceTabID: stateForWorkspaceTabID,
        selectedStateForContext: selectedStateForContext
      ) else { return .unavailable(Self.noWorkspaceTab()) }
      var presentation = currentState.presentation
      presentation.sendPending = false
      let result: ActionDispatchResult
      switch delivery {
      case .delivered:
        presentation.sendError = nil
        result = .succeeded(ActionDispatchReceipt(actionID: request.id))
      case .unavailable(let code):
        presentation.sendError = .deliveryUnavailable(diagnosticCode: code)
        result = .unavailable(Self.deliveryUnavailable(code))
      case .failed(let code):
        presentation.sendError = .deliveryFailed(diagnosticCode: code)
        let message = switch code {
        case .terminalPasteOutcomeUnknown, .terminalPasteTooLarge: code.pasteFailureMessage
        default: "Composer delivery failed."
        }
        result = .failed(Self.failure(request.id, message, code.rawValue))
      }
      let update = updatePresentation(tabID, presentation)
      guard case .updated = update else { return Self.dispatchResult(update, actionID: request.id) }
      return result
    }
    let reportFailure: @Sendable (ActionContextSnapshot, ActionDispatchResult) -> ActionDispatchResult = {
      context, result in
      switch result {
      case .failed, .unavailable: onSendFailure(context, result)
      default: break
      }
      return result
    }
    let sendHandler: @Sendable (
      ActionRequest, ActionContextSnapshot, @escaping @Sendable (ActionDispatchResult) -> Void
    ) -> ActionDispatchResult? = { request, context, completion in
      guard let state = selectedStateForContext(context) else {
        return .unavailable(Self.noWorkspaceTab())
      }

      guard !state.presentation.sendPending else { return .unavailable(Self.sendPending) }
      guard state.commentsReady else { return .unavailable(Self.commentsLoading) }
      guard state.draft.hasAuthorContent else {
        return .unavailable(Self.emptyDraft())
      }

      guard case .available(let target) = state.targetAvailability else {
        let reason = state.targetAvailability.unavailableReason ?? .noTerminalLikeTarget
        var presentation = state.presentation
        presentation.sendError = .targetUnavailable(reason)
        switch updatePresentation(state.workspaceTabID, presentation) {
        case .updated:
          break
        case .unavailable(let unavailable):
          return .unavailable(unavailable)
        case .failed(let failure):
          return .failed(failure)
        }
        return .unavailable(Self.targetUnavailable(reason))
      }

      let submittedDraft = state.draft
      let renderedText = submittedDraft.renderableText
      let submission = ComposerSendSubmission(
        workspaceTabID: state.workspaceTabID,
        submittedDraft: submittedDraft,
        renderedText: renderedText,
        target: target
      )

      if let startDelivery {
        var presentation = state.presentation
        presentation.sendPending = true
        let update = updatePresentation(state.workspaceTabID, presentation)
        guard case .updated = update else { return Self.dispatchResult(update, actionID: request.id) }
        guard let immediate = startDelivery(submission, { delivery in
          let result = finishDelivery(
            delivery, submission, request, context, clearAcknowledgedDraft ?? clearSubmittedDraft)
          completion(reportFailure(context, result))
        }) else { return nil }
        return finishDelivery(immediate, submission, request, context, clearSubmittedDraft)
      }
      return finishDelivery(deliver(submission), submission, request, context, clearSubmittedDraft)
    }
    send = { request, context, _ in
      if let result = sendHandler(request, context, { _ in }) {
        return reportFailure(context, result)
      }
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
    if startDelivery != nil {
      sendAsync = { request, context, _, _ in
        await withCheckedContinuation { continuation in
          if let result = sendHandler(request, context, { continuation.resume(returning: $0) }) {
            continuation.resume(returning: reportFailure(context, result))
          }
        }
      }
    } else {
      sendAsync = nil
    }
  }

  public static let unavailable = ComposerActionHandlers(
    toggleAvailability: unavailableAvailability,
    toggle: unavailableHandler,
    expandAvailability: unavailableAvailability,
    expand: unavailableHandler,
    compactAvailability: unavailableAvailability,
    compact: unavailableHandler,
    sendAvailability: unavailableAvailability,
    send: unavailableHandler,
    copyAvailability: unavailableAvailability,
    copy: unavailableHandler,
    clearAvailability: unavailableAvailability,
    clear: unavailableHandler
  )

  private init(
    toggleAvailability: @escaping ActionAvailabilityEvaluator,
    toggle: @escaping ActionHandler,
    expandAvailability: @escaping ActionAvailabilityEvaluator,
    expand: @escaping ActionHandler,
    compactAvailability: @escaping ActionAvailabilityEvaluator,
    compact: @escaping ActionHandler,
    sendAvailability: @escaping ActionAvailabilityEvaluator,
    send: @escaping ActionHandler,
    copyAvailability: @escaping ActionAvailabilityEvaluator,
    copy: @escaping ActionHandler,
    clearAvailability: @escaping ActionAvailabilityEvaluator,
    clear: @escaping ActionHandler
  ) {
    self.toggleAvailability = toggleAvailability
    self.toggle = toggle
    self.expandAvailability = expandAvailability
    self.expand = expand
    self.compactAvailability = compactAvailability
    self.compact = compact
    self.sendAvailability = sendAvailability
    self.send = send
    self.sendAsync = nil
    self.copyAvailability = copyAvailability
    self.copy = copy
    self.clearAvailability = clearAvailability
    self.clear = clear
    self.setDraft = Self.unavailableHandler
  }

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { _, _ in
    .unavailable(unavailableRuntime())
  }

  private static let unavailableHandler: ActionHandler = { _, _, _ in
    .unavailable(unavailableRuntime())
  }

  private static func composerScopedAvailability(_ state: ComposerActionState?)
    -> ActionAvailability
  {
    state == nil ? .unavailable(noWorkspaceTab()) : .available
  }

  private static let sendPending = ActionUnavailable(
    reason: "Composer send is already in progress.",
    diagnosticCode: ComposerSendDiagnosticCode.sendPending.rawValue
  )

  private static func sendAvailability(for state: ComposerActionState?) -> ActionAvailability {
    guard let state else {
      return .unavailable(noWorkspaceTab())
    }

    guard !state.presentation.sendPending else { return .unavailable(sendPending) }
    guard state.commentsReady else { return .unavailable(commentsLoading) }
    guard state.draft.hasAuthorContent else {
      return .unavailable(emptyDraft())
    }

    switch state.targetAvailability {
    case .available:
      return .available
    case .unavailable(let reason):
      return .unavailable(targetUnavailable(reason))
    }
  }

  private static func currentState(
    for workspaceTabID: WorkspaceTabID,
    context: ActionContextSnapshot,
    stateForWorkspaceTabID: (@Sendable (WorkspaceTabID) -> ComposerActionState?)?,
    selectedStateForContext: @Sendable (ActionContextSnapshot) -> ComposerActionState?
  ) -> ComposerActionState? {
    if let stateForWorkspaceTabID {
      return stateForWorkspaceTabID(workspaceTabID)
    }
    guard let state = selectedStateForContext(context), state.workspaceTabID == workspaceTabID
    else {
      return nil
    }
    return state
  }

  private static func dispatchResult(
    _ result: ComposerActionUpdateResult,
    actionID: ActionID
  ) -> ActionDispatchResult {
    switch result {
    case .updated:
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

  private static func noWorkspaceTab() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No workspace tab is available.",
      diagnosticCode: ComposerTargetUnavailableReason.noWorkspaceTab.rawValue
    )
  }

  private static func emptyDraft() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Composer draft is empty.",
      diagnosticCode: ComposerSendDiagnosticCode.emptyDraft.rawValue
    )
  }

  private static let commentsLoading = ActionUnavailable(
    reason: "Composer comments are still loading.",
    diagnosticCode: ComposerSendDiagnosticCode.commentsLoading.rawValue
  )

  private static func targetUnavailable(_ reason: ComposerTargetUnavailableReason)
    -> ActionUnavailable
  {
    ActionUnavailable(
      reason: "Composer target is unavailable.",
      diagnosticCode: reason.rawValue
    )
  }

  private static func deliveryUnavailable(_ diagnosticCode: ComposerSendDiagnosticCode)
    -> ActionUnavailable
  {
    ActionUnavailable(
      reason: "Composer delivery is unavailable.",
      diagnosticCode: diagnosticCode.rawValue
    )
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Composer runtime is not available.",
      diagnosticCode: ComposerSendDiagnosticCode.missingRuntime.rawValue
    )
  }

  private static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .retryable,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
