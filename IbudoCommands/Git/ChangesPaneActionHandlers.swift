import Foundation
import IbudoCore

public enum ChangesPaneAction: Sendable, Equatable {
  case refresh
  case selectFile(RepositoryRelativePath)
  case selectMode(ChangesPaneDiffMode)
  case toggleFileRail
  case stageSelectedFile
  case unstageSelectedFile
  case navigate(DiffNavigationTarget)
}

public enum ChangesPaneActionResult: Sendable, Equatable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public enum ChangesPaneActionKind: Sendable, Equatable {
  case refresh
  case selectFile
  case selectCombinedMode
  case selectUnstagedMode
  case selectStagedMode
  case toggleFileRail
  case stageSelectedFile
  case unstageSelectedFile
  case previousFile
  case nextFile
  case previousHunk
  case nextHunk
}

public struct ChangesPaneActionHandlers: Sendable {
  public typealias Dispatch =
    @MainActor @Sendable (PaneContentID, ChangesPaneAction) -> ChangesPaneActionResult
  public typealias Availability =
    @MainActor @Sendable (PaneContentID, ChangesPaneActionKind) -> ActionAvailability

  private let actionAvailability: Availability
  public let refresh: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectCombinedMode:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectUnstagedMode:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectStagedMode:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let toggleFileRail:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let stageSelectedFile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageSelectedFile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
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
    selectCombinedMode = Self.makeAction(
      .selectMode(.workingTreeCombined), dispatch: dispatch)
    selectUnstagedMode = Self.makeAction(.selectMode(.workingTree), dispatch: dispatch)
    selectStagedMode = Self.makeAction(.selectMode(.staged), dispatch: dispatch)
    toggleFileRail = Self.makeAction(.toggleFileRail, dispatch: dispatch)
    stageSelectedFile = Self.makeAction(.stageSelectedFile, dispatch: dispatch)
    unstageSelectedFile = Self.makeAction(.unstageSelectedFile, dispatch: dispatch)
    previousFile = Self.makeAction(.navigate(.previousFile), dispatch: dispatch)
    nextFile = Self.makeAction(.navigate(.nextFile), dispatch: dispatch)
    previousHunk = Self.makeAction(.navigate(.previousHunk), dispatch: dispatch)
    nextHunk = Self.makeAction(.navigate(.nextHunk), dispatch: dispatch)
  }

  public static let unavailable = ChangesPaneActionHandlers(
    availability: { _, _ in .unavailable(missingRuntime()) },
    dispatch: { _, _ in .unavailable(missingRuntime()) })

  public func availability(for kind: ChangesPaneActionKind) -> ActionAvailabilityEvaluator {
    let actionAvailability = actionAvailability
    return { _, context in
      guard let paneID = Self.targetPaneID(in: context) else {
        return .unavailable(Self.missingFocusedPane())
      }
      guard Thread.isMainThread else {
        return .unavailable(
          ActionUnavailable(
            reason: "Changes actions must run on the main thread.",
            diagnosticCode: "changes_action_off_main_thread"))
      }
      return MainActor.assumeIsolated { actionAvailability(paneID, kind) }
    }
  }

  public static func missingFocusedPane() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No focused Changes pane is available.",
      diagnosticCode: "missing_focused_changes_pane")
  }

  public static func missingRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The Changes pane runtime is unavailable.",
      diagnosticCode: "missing_changes_pane_runtime")
  }

  private static func makeAction(
    _ action: ChangesPaneAction,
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
            message: "The selected Changes path is invalid.",
            diagnosticCode: "invalid_changes_file_path"))
      }
      return execute(
        request: request, context: context, action: .selectFile(path), dispatch: dispatch)
    }
  }

  private static func execute(
    request: ActionRequest,
    context: ActionContextSnapshot,
    action: ChangesPaneAction,
    dispatch: Dispatch
  ) -> ActionDispatchResult {
    guard let paneID = targetPaneID(in: context) else {
      return .unavailable(missingFocusedPane())
    }
    guard Thread.isMainThread else {
      return .failed(
        failure(
          actionID: request.id,
          message: "Changes actions must run on the main thread.",
          diagnosticCode: "changes_action_off_main_thread"))
    }
    return result(
      actionID: request.id,
      MainActor.assumeIsolated { dispatch(paneID, action) })
  }

  private static func targetPaneID(in context: ActionContextSnapshot) -> PaneContentID? {
    guard let pane = context.selectedOrCurrentPane, pane.kind == .changes else { return nil }
    return pane.id
  }

  private static func result(
    actionID: ActionID,
    _ result: ChangesPaneActionResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      .unavailable(unavailable)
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
