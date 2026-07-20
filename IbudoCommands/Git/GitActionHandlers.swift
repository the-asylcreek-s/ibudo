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
  public let stageFolderAvailability: ActionAvailabilityEvaluator
  public let stageFolder: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let unstageFolderAvailability: ActionAvailabilityEvaluator
  public let unstageFolder: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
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
    stageFolderAvailability: @escaping ActionAvailabilityEvaluator = Self.folderPayloadAvailability,
    stageFolder:
      @escaping @MainActor @Sendable (RepoActionContext, String, String, ActionContextSnapshot) ->
      GitActionResult = { _, _, _, _ in .unavailable(unavailableRuntime()) },
    unstageFolderAvailability: @escaping ActionAvailabilityEvaluator = Self
      .folderPayloadAvailability,
    unstageFolder:
      @escaping @MainActor @Sendable (RepoActionContext, String, String, ActionContextSnapshot) ->
      GitActionResult = { _, _, _, _ in .unavailable(unavailableRuntime()) },
    commitAvailability: @escaping ActionAvailabilityEvaluator = Self.commitPayloadAvailability,
    commit:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) }
  ) {
    self.openChangesAvailability = openChangesAvailability
    self.openChanges = Self.optionalPathAction(openChangesAvailability, openChanges)
    self.refreshAvailability = refreshAvailability
    self.refresh = Self.repositoryAction(refreshAvailability, refresh)
    self.stageAllAvailability = stageAllAvailability
    self.stageAll = Self.repositoryAction(stageAllAvailability, stageAll)
    self.unstageAllAvailability = unstageAllAvailability
    self.unstageAll = Self.repositoryAction(unstageAllAvailability, unstageAll)
    self.stageFileAvailability = stageFileAvailability
    self.stageFile = Self.requiredPathAction(stageFileAvailability, stageFile)
    self.unstageFileAvailability = unstageFileAvailability
    self.unstageFile = Self.requiredPathAction(unstageFileAvailability, unstageFile)
    self.stageFolderAvailability = stageFolderAvailability
    self.stageFolder = Self.folderAction(stageFolderAvailability, stageFolder)
    self.unstageFolderAvailability = unstageFolderAvailability
    self.unstageFolder = Self.folderAction(unstageFolderAvailability, unstageFolder)
    self.commitAvailability = commitAvailability
    self.commit = Self.optionalTrimmedMessageAction(commitAvailability, commit)
  }

  private enum PayloadResolution<Payload: Sendable>: Sendable {
    case valid(Payload)
    case invalid(ActionUnavailable)
  }

  private struct FolderPayload: Sendable {
    let path: String
    let section: String
  }

  private static func action<Payload: Sendable>(
    _ availability: @escaping ActionAvailabilityEvaluator,
    payload: @escaping @Sendable (ActionRequest) -> PayloadResolution<Payload>,
    operation:
      @escaping @MainActor @Sendable (RepoActionContext, Payload, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      if let result = unavailableResult(availability(request, context)) {
        return result
      }
      guard let repo = context.repo else {
        return .unavailable(missingResolvedRepo())
      }
      let resolvedPayload: Payload
      switch payload(request) {
      case .valid(let value):
        resolvedPayload = value
      case .invalid(let unavailable):
        return .unavailable(unavailable)
      }
      guard Thread.isMainThread else {
        return .failed(
          failure(request.id, "Git actions must run on the main thread.", "git_off_main_thread")
        )
      }
      return dispatch(
        request.id,
        MainActor.assumeIsolated { operation(repo, resolvedPayload, context) }
      )
    }
  }

  private static func repositoryAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, ActionContextSnapshot) -> GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(
      availability,
      payload: { _ in .valid(()) },
      operation: { repo, _, context in operation(repo, context) }
    )
  }

  private static func requiredPathAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(
      availability,
      payload: { request -> PayloadResolution<String> in
        guard let path = stringPayload("path", in: request) else {
          return .invalid(missingGitPath())
        }
        return .valid(path)
      },
      operation: operation
    )
  }

  private static func optionalPathAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(
      availability,
      payload: { request -> PayloadResolution<String?> in
        guard request.payload["path"] != nil else {
          return .valid(nil)
        }
        guard let path = stringPayload("path", in: request) else {
          return .invalid(missingGitPath())
        }
        return .valid(path)
      },
      operation: operation
    )
  }

  private static func folderAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, String, String, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(
      availability,
      payload: { request -> PayloadResolution<FolderPayload> in
        guard let path = stringPayload("path", in: request) else {
          return .invalid(missingGitPath())
        }
        guard let section = stringPayload("section", in: request) else {
          return .invalid(missingGitSection())
        }
        return .valid(FolderPayload(path: path, section: section))
      },
      operation: { repo, payload, context in
        operation(repo, payload.path, payload.section, context)
      }
    )
  }

  private static func optionalTrimmedMessageAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(
      availability,
      payload: { request in
        guard request.payload["message"] != nil else {
          return .valid(nil)
        }
        guard let message = trimmedStringPayload("message", in: request) else {
          return .invalid(emptyCommitMessage())
        }
        return .valid(message)
      },
      operation: operation
    )
  }

  public static let unavailable = GitActionHandlers(
    openChangesAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    openChanges: { _, _, _ in .unavailable(unavailableRuntime()) },
    refreshAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    stageAllAvailability: unavailableRuntimeAvailability(Self.stageAllAvailability),
    unstageAllAvailability: unavailableRuntimeAvailability(Self.unstageAllAvailability),
    stageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    unstageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    stageFolderAvailability: unavailableRuntimeAvailability(Self.folderPayloadAvailability),
    unstageFolderAvailability: unavailableRuntimeAvailability(Self.folderPayloadAvailability),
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

  public static let folderPayloadAvailability: ActionAvailabilityEvaluator = { request, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    guard stringPayload("path", in: request) != nil else {
      return .unavailable(missingGitPath())
    }
    guard stringPayload("section", in: request) != nil else {
      return .unavailable(missingGitSection())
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

  public static func missingGitSection() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No Git panel section was provided.",
      diagnosticCode: "missing_git_section"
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
