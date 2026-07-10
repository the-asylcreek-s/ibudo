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
  public let refreshAvailability: ActionAvailabilityEvaluator
  public let refresh: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let stageAllAvailability: ActionAvailabilityEvaluator
  public let stageAll: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageAllAvailability: ActionAvailabilityEvaluator
  public let unstageAll: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let stageFileAvailability: ActionAvailabilityEvaluator
  public let stageFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageFileAvailability: ActionAvailabilityEvaluator
  public let unstageFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let commitAvailability: ActionAvailabilityEvaluator
  public let commit: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    openChangesAvailability: @escaping ActionAvailabilityEvaluator = Self.resolvedRepoAvailability,
    openChanges:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult,
    refreshAvailability: @escaping ActionAvailabilityEvaluator = Self.resolvedRepoAvailability,
    refresh:
      @escaping @MainActor @Sendable (RepoActionContext, ActionContextSnapshot) ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    stageAllAvailability: @escaping ActionAvailabilityEvaluator = Self.stageAllAvailability,
    stageAll:
      @escaping @MainActor @Sendable (RepoActionContext, ActionContextSnapshot) ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    unstageAllAvailability: @escaping ActionAvailabilityEvaluator = Self.unstageAllAvailability,
    unstageAll:
      @escaping @MainActor @Sendable (RepoActionContext, ActionContextSnapshot) ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    stageFileAvailability: @escaping ActionAvailabilityEvaluator = Self.pathPayloadAvailability,
    stageFile:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    unstageFileAvailability: @escaping ActionAvailabilityEvaluator = Self.pathPayloadAvailability,
    unstageFile:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    commitAvailability: @escaping ActionAvailabilityEvaluator = Self.commitPayloadAvailability,
    commit:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) }
  ) {
    self.openChangesAvailability = openChangesAvailability
    self.openChanges = { request, context in
      if let result = Self.unavailableResult(openChangesAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      let selectedPath: String?
      switch Self.optionalStringPayload("path", in: request, missing: Self.missingGitPath()) {
      case .valid(let path):
        selectedPath = path
      case .invalid(let unavailable):
        return .unavailable(unavailable)
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(
        request.id, MainActor.assumeIsolated { openChanges(repo, selectedPath, context) })
    }
    self.refreshAvailability = refreshAvailability
    self.refresh = { request, context in
      if let result = Self.unavailableResult(refreshAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { refresh(repo, context) })
    }
    self.stageAllAvailability = stageAllAvailability
    self.stageAll = { request, context in
      if let result = Self.unavailableResult(stageAllAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { stageAll(repo, context) })
    }
    self.unstageAllAvailability = unstageAllAvailability
    self.unstageAll = { request, context in
      if let result = Self.unavailableResult(unstageAllAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { unstageAll(repo, context) })
    }
    self.stageFileAvailability = stageFileAvailability
    self.stageFile = { request, context in
      if let result = Self.unavailableResult(stageFileAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard let path = Self.stringPayload("path", in: request) else {
        return .unavailable(Self.missingGitPath())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { stageFile(repo, path, context) })
    }
    self.unstageFileAvailability = unstageFileAvailability
    self.unstageFile = { request, context in
      if let result = Self.unavailableResult(unstageFileAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      guard let path = Self.stringPayload("path", in: request) else {
        return .unavailable(Self.missingGitPath())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(
        request.id, MainActor.assumeIsolated { unstageFile(repo, path, context) })
    }
    self.commitAvailability = commitAvailability
    self.commit = { request, context in
      if let result = Self.unavailableResult(commitAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(Self.missingResolvedRepo())
      }
      let message: String?
      switch Self.optionalTrimmedStringPayload("message", in: request) {
      case .valid(let payloadMessage):
        message = payloadMessage
      case .invalid:
        return .unavailable(Self.emptyCommitMessage())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return Self.dispatch(request.id, MainActor.assumeIsolated { commit(repo, message, context) })
    }
  }

  public static let unavailable = GitActionHandlers(
    openChangesAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    openChanges: { _, _, _ in .unavailable(unavailableRuntime()) },
    refreshAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    stageAllAvailability: unavailableRuntimeAvailability(Self.stageAllAvailability),
    unstageAllAvailability: unavailableRuntimeAvailability(Self.unstageAllAvailability),
    stageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    unstageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    commitAvailability: unavailableRuntimeAvailability(Self.commitPayloadAvailability)
  )

  public static let resolvedRepoAvailability: ActionAvailabilityEvaluator = { _, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    return .available
  }

  public static let pathPayloadAvailability: ActionAvailabilityEvaluator = { request, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    guard stringPayload("path", in: request) != nil else {
      return .unavailable(missingGitPath())
    }
    return .available
  }

  public static let stageAllAvailability: ActionAvailabilityEvaluator = { _, context in
    guard let repo = context.repo else {
      return .unavailable(missingResolvedRepo())
    }
    guard repo.hasUnstagedChanges else {
      return .unavailable(missingUnstagedChanges())
    }
    return .available
  }

  public static let unstageAllAvailability: ActionAvailabilityEvaluator = { _, context in
    guard let repo = context.repo else {
      return .unavailable(missingResolvedRepo())
    }
    guard repo.hasStagedChanges else {
      return .unavailable(missingStagedChangesToUnstage())
    }
    return .available
  }

  public static let commitPayloadAvailability: ActionAvailabilityEvaluator = { request, context in
    guard let repo = context.repo else {
      return .unavailable(missingResolvedRepo())
    }
    guard repo.hasStagedChanges else {
      return .unavailable(missingStagedChanges())
    }
    if request.payload["message"] != nil, trimmedStringPayload("message", in: request) == nil {
      return .unavailable(emptyCommitMessage())
    }
    return .available
  }

  private static func unavailableRuntimeAvailability(
    _ availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      switch availability(request, context) {
      case .available:
        return .unavailable(unavailableRuntime())
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      case .hidden(let unavailable):
        return .hidden(unavailable)
      }
    }
  }

  private static func unavailableResult(_ availability: ActionAvailability) -> ActionDispatchResult?
  {
    switch availability {
    case .available:
      return nil
    case .unavailable(let unavailable), .hidden(let unavailable):
      return .unavailable(unavailable)
    }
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

  public static func missingGitPath() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No Git snapshot row path was provided.",
      diagnosticCode: "missing_git_path"
    )
  }

  public static func missingStagedChanges() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No staged changes are available to commit.",
      diagnosticCode: "missing_staged_changes"
    )
  }

  public static func missingUnstagedChanges() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No unstaged changes are available to stage.",
      diagnosticCode: "missing_unstaged_changes"
    )
  }

  public static func missingStagedChangesToUnstage() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No staged changes are available to unstage.",
      diagnosticCode: "missing_staged_changes"
    )
  }

  public static func emptyCommitMessage() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A non-empty commit message is required.",
      diagnosticCode: "empty_commit_message"
    )
  }

  private static func trimmedStringPayload(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key] else {
      return nil
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func stringPayload(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key], !value.isEmpty else {
      return nil
    }
    return value
  }

  private enum OptionalStringPayload {
    case valid(String?)
    case invalid(ActionUnavailable)
  }

  private static func optionalTrimmedStringPayload(
    _ key: String,
    in request: ActionRequest
  ) -> OptionalStringPayload {
    guard request.payload[key] != nil else {
      return .valid(nil)
    }
    guard let value = trimmedStringPayload(key, in: request) else {
      return .invalid(missingGitPath())
    }
    return .valid(value)
  }

  private static func optionalStringPayload(
    _ key: String,
    in request: ActionRequest,
    missing: ActionUnavailable
  ) -> OptionalStringPayload {
    guard request.payload[key] != nil else {
      return .valid(nil)
    }
    guard let value = stringPayload(key, in: request) else {
      return .invalid(missing)
    }
    return .valid(value)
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
