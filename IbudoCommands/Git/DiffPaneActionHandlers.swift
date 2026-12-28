import Foundation
import IbudoCore

public enum DiffPaneAction: Sendable, Equatable {
  case refresh
  case selectFile(RepositoryRelativePath)
  case showUncommitted
  case showBranchChanges
  case toggleFileRail
  case toggleAllFiles
  case stageSelectedFile
  case unstageSelectedFile
  case stageAll
  case unstageAll
  /// The first dispatch asks for confirmation; the confirmed one reverts.
  case revertAll(confirmed: Bool)
  case navigate(DiffNavigationTarget)
}

public enum DiffPaneActionResult: Sendable, Equatable {
  case succeeded
  case unavailable(ActionUnavailable)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(ActionDispatchFailure)
}

public enum DiffPaneActionKind: Sendable, Equatable {
  case refresh
  case selectFile
  case showUncommitted
  case showBranchChanges
  case toggleFileRail
  case toggleAllFiles
  case stageSelectedFile
  case unstageSelectedFile
  case stageAll
  case unstageAll
  case revertAll
  case previousFile
  case nextFile
  case previousHunk
  case nextHunk
}

public struct DiffPaneActionHandlers: Sendable {
  public typealias Dispatch =
    @MainActor @Sendable (PaneContentID, DiffPaneAction) -> DiffPaneActionResult
  public typealias Availability =
    @MainActor @Sendable (PaneContentID, DiffPaneActionKind) -> ActionAvailability

  private let actionAvailability: Availability
  public let refresh: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let showUncommitted:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let showBranchChanges:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let toggleFileRail:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let toggleAllFiles:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let stageSelectedFile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageSelectedFile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let stageAll: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageAll: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let revertAll: AsyncActionHandler
  public let previousFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let nextFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let previousHunk: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let nextHunk: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping Availability = { _, _ in .available },
    dispatch: @escaping Dispatch
  ) {
    actionAvailability = availability
    refresh = Self.makeAction(.refresh, dispatch: dispatch)
    selectFile = Self.makeSelectFileAction(dispatch: dispatch)
    showUncommitted = Self.makeAction(.showUncommitted, dispatch: dispatch)
    showBranchChanges = Self.makeAction(.showBranchChanges, dispatch: dispatch)
    toggleFileRail = Self.makeAction(.toggleFileRail, dispatch: dispatch)
    toggleAllFiles = Self.makeAction(.toggleAllFiles, dispatch: dispatch)
    stageSelectedFile = Self.makeAction(.stageSelectedFile, dispatch: dispatch)
    unstageSelectedFile = Self.makeAction(.unstageSelectedFile, dispatch: dispatch)
    stageAll = Self.makeAction(.stageAll, dispatch: dispatch)
    unstageAll = Self.makeAction(.unstageAll, dispatch: dispatch)
    revertAll = { request, context, confirmation, _ in
      var confirmed = false
      if case .confirmed = confirmation { confirmed = true }
      return Self.execute(
        request: request, context: context, action: .revertAll(confirmed: confirmed),
        dispatch: dispatch)
    }
    previousFile = Self.makeAction(.navigate(.previousFile), dispatch: dispatch)
    nextFile = Self.makeAction(.navigate(.nextFile), dispatch: dispatch)
    previousHunk = Self.makeAction(.navigate(.previousHunk), dispatch: dispatch)
    nextHunk = Self.makeAction(.navigate(.nextHunk), dispatch: dispatch)
  }

  public static let unavailable = DiffPaneActionHandlers(
    availability: { _, _ in .unavailable(missingRuntime()) },
    dispatch: { _, _ in .unavailable(missingRuntime()) })

  public func availability(for kind: DiffPaneActionKind) -> ActionAvailabilityEvaluator {
    let actionAvailability = actionAvailability
    return { _, context in
      guard let paneID = Self.targetPaneID(in: context) else {
        return .unavailable(Self.missingFocusedPane())
      }
      guard Thread.isMainThread else {
        return .unavailable(
          ActionUnavailable(
            reason: "Diff pane actions must run on the main thread.",
            diagnosticCode: "diff_action_off_main_thread"))
      }
      return MainActor.assumeIsolated { actionAvailability(paneID, kind) }
    }
  }

  public static func missingFocusedPane() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No focused Diff pane is available.",
      diagnosticCode: "missing_focused_diff_pane")
  }

  public static func missingRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The Diff pane runtime is unavailable.",
      diagnosticCode: "missing_diff_pane_runtime")
  }

  private static func makeAction(
    _ action: DiffPaneAction,
    dispatch: @escaping Dispatch
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      execute(request: request, context: context, action: action, dispatch: dispatch)
    }
  }

  private static func makeSelectFileAction(
    dispatch: @escaping Dispatch
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      guard case .string(let rawPath) = request.payload["path"],
        let path = RepositoryRelativePath(rawValue: rawPath)
      else {
        return .failed(
          failure(
            actionID: request.id,
            message: "The selected Diff path is invalid.",
            diagnosticCode: "invalid_diff_file_path"))
      }
      return execute(
        request: request, context: context, action: .selectFile(path), dispatch: dispatch)
    }
  }

  private static func execute(
    request: ActionRequest,
    context: ActionContextSnapshot,
    action: DiffPaneAction,
    dispatch: Dispatch
  ) -> ActionDispatchResult {
    guard let paneID = targetPaneID(in: context) else {
      return .unavailable(missingFocusedPane())
    }
    guard Thread.isMainThread else {
      return .failed(
        failure(
          actionID: request.id,
          message: "Diff pane actions must run on the main thread.",
          diagnosticCode: "diff_action_off_main_thread"))
    }
    return result(
      actionID: request.id,
      MainActor.assumeIsolated { dispatch(paneID, action) })
  }

  private static func targetPaneID(in context: ActionContextSnapshot) -> PaneContentID? {
    guard let pane = context.selectedOrCurrentPane, pane.kind == .diff else { return nil }
    return pane.id
  }

  private static func result(
    actionID: ActionID,
    _ result: DiffPaneActionResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      .unavailable(unavailable)
    case .requiresConfirmation(let prompt):
      .requiresConfirmation(prompt)
    case .failed(let failure):
      .failed(failure)
    }
  }

  private static func failure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .git,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode))
  }
}
