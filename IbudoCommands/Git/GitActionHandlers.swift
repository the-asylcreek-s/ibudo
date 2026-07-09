import Foundation
import IbudoCore

public enum GitActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct GitActionHandlers: Sendable {
  public let openChangesAvailability: ActionAvailabilityEvaluator
  public let openChanges: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    openChangesAvailability: @escaping ActionAvailabilityEvaluator = Self.resolvedRepoAvailability,
    openChanges:
      @escaping @MainActor @Sendable (RepoActionContext, ActionContextSnapshot) ->
      GitActionResult
  ) {
    self.openChangesAvailability = openChangesAvailability
    self.openChanges = { request, context in
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { openChanges(repo, context) })
    }
  }

  public static let unavailable = GitActionHandlers(
    openChangesAvailability: { _, context in
      resolvedRepoAvailabilityForUnavailableRuntime(context)
    },
    openChanges: { _, _ in .unavailable(unavailableRuntime()) }
  )

  public static let resolvedRepoAvailability: ActionAvailabilityEvaluator = { _, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    return .available
  }

  private static func resolvedRepoAvailabilityForUnavailableRuntime(
    _ context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    return .unavailable(unavailableRuntime())
  }

  private static func dispatch(
    _ actionID: ActionID,
    _ result: GitActionResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

  public static func missingResolvedRepo() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No resolved Git repository is available for the focused context.",
      diagnosticCode: "missing_resolved_git_context"
    )
  }

  public static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Git runtime is not available yet.",
      diagnosticCode: "missing_git_runtime"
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
        domain: .git,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
