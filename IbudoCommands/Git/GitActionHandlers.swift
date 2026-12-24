import Foundation
import IbudoCore

public enum GitActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

/// What `git.open_diff_pane` should show: an optional file in the Uncommitted scope.
public struct GitOpenDiffTarget: Equatable, Sendable {
  public let path: String?

  public init(path: String? = nil) {
    self.path = path
  }
}

public struct GitActionHandlers: Sendable {
  public let openDiffPaneAvailability: ActionAvailabilityEvaluator
  public let openDiffPane: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  /// Set when the open can be awaited, so the palette restores focus only after the pane holds it.
  public let openDiffPaneAsync: AsyncActionHandler?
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
  public let amend: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let commitAvailability: ActionAvailabilityEvaluator
  public let commit: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let nativeHistoryAvailability: ActionAvailabilityEvaluator
  public let openCommitDiff: AsyncActionHandler
  public let openStashDiff: AsyncActionHandler
  public let createStashAvailability: ActionAvailabilityEvaluator
  public let createStash: AsyncActionHandler
  public let stashMutationAvailability: ActionAvailabilityEvaluator
  public let stashAction: AsyncActionHandler
  public let revertAllAvailability: ActionAvailabilityEvaluator
  public let revertAll: AsyncActionHandler

  public init(
    openDiffPaneAvailability: @escaping ActionAvailabilityEvaluator = Self.resolvedRepoAvailability,
    openDiffPane:
      @escaping @MainActor @Sendable (RepoActionContext, GitOpenDiffTarget, ActionContextSnapshot) ->
      GitActionResult,
    openDiffPaneAsync:
      (@MainActor @Sendable (RepoActionContext, GitOpenDiffTarget, ActionContextSnapshot) async ->
        GitActionResult)? = nil,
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
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    amend:
      @escaping @MainActor @Sendable (RepoActionContext, String?, ActionContextSnapshot) ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    nativeHistoryAvailability:
      @escaping ActionAvailabilityEvaluator = Self.nativeTargetAvailability,
    openCommitDiff:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) async ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    openStashDiff:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) async ->
      GitActionResult = { _, _, _ in .unavailable(unavailableRuntime()) },
    createStashAvailability:
      @escaping ActionAvailabilityEvaluator = Self.createStashAvailability,
    createStash:
      @escaping @MainActor @Sendable (
        RepoActionContext, GitStashCreateTarget, String?, ActionContextSnapshot
      ) async -> GitActionResult = { _, _, _, _ in .unavailable(unavailableRuntime()) },
    stashMutationAvailability:
      @escaping ActionAvailabilityEvaluator = Self.nativeTargetAvailability,
    stashAction:
      @escaping @MainActor @Sendable (
        GitStashActionKind, RepoActionContext, String, ActionContextSnapshot,
        ActionDispatchConfirmation
      ) async -> ActionDispatchResult = { _, _, _, _, _ in
        .unavailable(unavailableRuntime())
      },
    revertAllAvailability: @escaping ActionAvailabilityEvaluator = Self.revertAllAvailability,
    revertAll:
      @escaping @MainActor @Sendable (
        RepoActionContext, ActionContextSnapshot, ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _, _ in .unavailable(unavailableRuntime()) }
  ) {
    self.openDiffPaneAvailability = openDiffPaneAvailability
    self.openDiffPane = Self.openDiffPaneAction(openDiffPaneAvailability, openDiffPane)
    self.openDiffPaneAsync = openDiffPaneAsync.map {
      Self.openDiffPaneAsyncAction(openDiffPaneAvailability, $0)
    }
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
    self.amend = Self.optionalTrimmedMessageAction(commitAvailability, amend)
    self.nativeHistoryAvailability = nativeHistoryAvailability
    self.openCommitDiff = Self.nativeTargetAsyncAction(
      nativeHistoryAvailability,
      operation: openCommitDiff
    )
    self.openStashDiff = Self.nativeTargetAsyncAction(
      nativeHistoryAvailability,
      operation: openStashDiff
    )
    self.createStashAvailability = createStashAvailability
    self.createStash = Self.createStashAsyncAction(createStash)
    self.stashMutationAvailability = stashMutationAvailability
    self.stashAction = Self.stashAsyncAction(
      stashMutationAvailability,
      operation: stashAction
    )
    self.revertAllAvailability = revertAllAvailability
    self.revertAll = { request, context, confirmation, _ in
      if let result = Self.unavailableResult(revertAllAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo else { return .unavailable(Self.missingResolvedRepo()) }
      return revertAll(repo, context, confirmation)
    }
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

  private static func openDiffTarget(_ request: ActionRequest) -> PayloadResolution<GitOpenDiffTarget> {
    var path: String?
    if request.payload["path"] != nil {
      guard let value = stringPayload("path", in: request) else { return .invalid(missingGitPath()) }
      path = value
    }
    return .valid(GitOpenDiffTarget(path: path))
  }

  private static func openDiffPaneAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, GitOpenDiffTarget, ActionContextSnapshot) ->
      GitActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    action(availability, payload: openDiffTarget, operation: operation)
  }

  private static func openDiffPaneAsyncAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    _ operation:
      @escaping @MainActor @Sendable (RepoActionContext, GitOpenDiffTarget, ActionContextSnapshot) async ->
      GitActionResult
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) { return result }
      guard let repo = context.repo else { return .unavailable(missingResolvedRepo()) }
      switch openDiffTarget(request) {
      case .invalid(let unavailable): return .unavailable(unavailable)
      case .valid(let target): return dispatch(request.id, await operation(repo, target, context))
      }
    }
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

  private static func nativeTargetAsyncAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    operation:
      @escaping @MainActor @Sendable (RepoActionContext, String, ActionContextSnapshot) async ->
      GitActionResult
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(availability(request, context)) {
        return result
      }
      guard let repo = context.repo, let targetID = stringPayload("target_id", in: request) else {
        return .unavailable(missingNativeTarget())
      }
      return dispatch(request.id, await operation(repo, targetID, context))
    }
  }

  private static func createStashAsyncAction(
    _ operation:
      @escaping @MainActor @Sendable (
        RepoActionContext, GitStashCreateTarget, String?, ActionContextSnapshot
      ) async -> GitActionResult
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      if let result = unavailableResult(createStashAvailability(request, context)) {
        return result
      }
      guard let repo = context.repo,
        let rawTarget = stringPayload("target", in: request),
        let target = GitStashCreateTarget(rawValue: rawTarget)
      else {
        return .unavailable(invalidStashTarget())
      }
      let message: String? = request.payload["message"].flatMap {
        guard case .string(let value) = $0 else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
      }
      return dispatch(request.id, await operation(repo, target, message, context))
    }
  }

  private static func stashAsyncAction(
    _ availability: @escaping ActionAvailabilityEvaluator,
    operation:
      @escaping @MainActor @Sendable (
        GitStashActionKind, RepoActionContext, String, ActionContextSnapshot,
        ActionDispatchConfirmation
      ) async -> ActionDispatchResult
  ) -> AsyncActionHandler {
    { request, context, confirmation, _ in
      if let result = unavailableResult(availability(request, context)) {
        return result
      }
      guard let action = GitStashActionKind(actionID: request.id),
        let repo = context.repo,
        let targetID = stringPayload("target_id", in: request)
      else {
        return .unavailable(missingNativeTarget())
      }
      return await operation(action, repo, targetID, context, confirmation)
    }
  }

  public static let unavailable = GitActionHandlers(
    openDiffPaneAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    openDiffPane: { _, _, _ in .unavailable(unavailableRuntime()) },
    refreshAvailability: unavailableRuntimeAvailability(Self.resolvedRepoAvailability),
    stageAllAvailability: unavailableRuntimeAvailability(Self.stageAllAvailability),
    unstageAllAvailability: unavailableRuntimeAvailability(Self.unstageAllAvailability),
    stageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    unstageFileAvailability: unavailableRuntimeAvailability(Self.pathPayloadAvailability),
    stageFolderAvailability: unavailableRuntimeAvailability(Self.folderPayloadAvailability),
    unstageFolderAvailability: unavailableRuntimeAvailability(Self.folderPayloadAvailability),
    commitAvailability: unavailableRuntimeAvailability(Self.commitPayloadAvailability),
    revertAllAvailability: unavailableRuntimeAvailability(Self.revertAllAvailability)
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

  public static let revertAllAvailability: ActionAvailabilityEvaluator = { _, context in
    guard let repo = context.repo else {
      return .unavailable(missingResolvedRepo())
    }
    guard repo.hasUnstagedChanges else {
      return .unavailable(
        ActionUnavailable(
          reason: "No unstaged changes are available to revert.",
          diagnosticCode: "missing_unstaged_changes"))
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

  public static let nativeTargetAvailability: ActionAvailabilityEvaluator = { request, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    guard stringPayload("target_id", in: request) != nil else {
      return .unavailable(missingNativeTarget())
    }
    return .available
  }

  public static let createStashAvailability: ActionAvailabilityEvaluator = { request, context in
    guard context.repo != nil else {
      return .unavailable(missingResolvedRepo())
    }
    guard let rawTarget = stringPayload("target", in: request),
      GitStashCreateTarget(rawValue: rawTarget) != nil
    else {
      return .unavailable(invalidStashTarget())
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

  public static func missingNativeTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No current native Git row target was provided.",
      diagnosticCode: "missing_git_native_target"
    )
  }

  public static func invalidStashTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The stash target is not supported.",
      diagnosticCode: "invalid_git_stash_target"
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

extension GitStashActionKind {
  public var actionID: ActionID {
    switch self {
    case .apply: "git.apply_stash"
    case .pop: "git.pop_stash"
    case .drop: "git.drop_stash"
    }
  }

  fileprivate init?(actionID: ActionID) {
    switch actionID.rawValue {
    case "git.apply_stash": self = .apply
    case "git.pop_stash": self = .pop
    case "git.drop_stash": self = .drop
    default: return nil
    }
  }
}
