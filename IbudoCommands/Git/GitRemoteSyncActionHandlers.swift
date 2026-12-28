import Foundation
import IbudoCore

public enum GitRemoteSyncActionResolution: Sendable, Equatable {
  case accepted(GitRemoteSyncAction)
  case rejected(ActionUnavailable)
}

public struct GitRemoteSyncActionHandlers: Sendable {
  public typealias Resolve =
    @Sendable (ActionRequest, ActionContextSnapshot) -> GitRemoteSyncActionResolution
  public typealias Dispatch =
    @MainActor @Sendable (GitRemoteSyncAction, ActionContextSnapshot) async -> GitActionResult

  public typealias Variants = @Sendable (ActionContextSnapshot) -> GitRemoteSyncVariantAvailability
  public typealias CopyRemoteURL =
    @MainActor @Sendable (GitRemoteName, ActionContextSnapshot) async -> GitActionResult

  public let availability: ActionAvailabilityEvaluator
  public let variants: Variants
  public let fetch: AsyncActionHandler
  public let fetchPrune: AsyncActionHandler
  public let fetchAll: AsyncActionHandler
  public let pull: AsyncActionHandler
  public let pullMerge: AsyncActionHandler
  public let pullRebase: AsyncActionHandler
  public let push: AsyncActionHandler
  public let publish: AsyncActionHandler
  public let copyRemoteURL: AsyncActionHandler

  public init(
    resolve: @escaping Resolve,
    dispatch: @escaping Dispatch = { _, _ in .unavailable(unavailableRuntime()) },
    variants: @escaping Variants = { _ in .none },
    copyRemoteURL: @escaping CopyRemoteURL = { _, _ in .unavailable(unavailableRuntime()) }
  ) {
    let evaluate = Self.evaluator(resolve: resolve)
    availability = evaluate
    self.variants = variants
    fetch = Self.handler(resolve: resolve, dispatch: dispatch)
    fetchPrune = Self.handler(resolve: resolve, dispatch: dispatch)
    fetchAll = Self.handler(resolve: resolve, dispatch: dispatch)
    pull = Self.handler(resolve: resolve, dispatch: dispatch)
    pullMerge = Self.handler(resolve: resolve, dispatch: dispatch)
    pullRebase = Self.handler(resolve: resolve, dispatch: dispatch)
    push = Self.handler(resolve: resolve, dispatch: dispatch)
    publish = Self.handler(resolve: resolve, dispatch: dispatch)
    self.copyRemoteURL = { request, context, _, _ in
      if let unavailable = Self.copyRemoteURLUnavailable(request, context) {
        return .unavailable(unavailable)
      }
      guard case .string(let name) = request.payload["remote"], let remote = try? GitRemoteName(name)
      else { return .unavailable(Self.remoteSelectionRequired()) }
      return Self.actionDispatchResult(request.id, await copyRemoteURL(remote, context))
    }
  }

  /// Copying a remote's URL changes nothing in Git, so it skips the remote-sync policy.
  public static let copyRemoteURLAvailability: ActionAvailabilityEvaluator = { request, context in
    copyRemoteURLUnavailable(request, context).map { .unavailable($0) } ?? .available
  }

  private static func copyRemoteURLUnavailable(
    _ request: ActionRequest, _ context: ActionContextSnapshot
  ) -> ActionUnavailable? {
    if let unavailable = baseUnavailable(context) { return unavailable }
    guard case .string(let name) = request.payload["remote"], (try? GitRemoteName(name)) != nil
    else { return remoteSelectionRequired() }
    return nil
  }

  public static let unavailable = GitRemoteSyncActionHandlers(
    resolve: { request, context in
      if let unavailable = baseUnavailable(context) { return .rejected(unavailable) }
      guard isRemoteSyncAction(request.id) else { return .rejected(unknownAction()) }
      return .rejected(unavailableRuntime())
    })

  public static func unavailable(_ reason: GitRemoteSyncUnavailableReason) -> ActionUnavailable {
    switch reason {
    case .noRepository:
      return missingRepository()
    case .remoteContext:
      return remoteContext()
    case .detachedHead:
      return ActionUnavailable(
        reason: "This action requires an attached current branch.",
        diagnosticCode: "git_remote_detached_head")
    case .noRemotes:
      return ActionUnavailable(
        reason: "No configured Git remote is available.",
        diagnosticCode: "git_remote_no_remotes")
    case .noUpstream:
      return noUpstream()
    case .upstreamAlreadyConfigured:
      return upstreamConfigured()
    case .optionLikePullRemote:
      return ActionUnavailable(
        reason: "Rename or reconfigure the upstream remote before pulling.",
        diagnosticCode: "git_remote_pull_option_like_remote")
    case .missingUpstreamTrackingRef:
      return ActionUnavailable(
        reason: "The exact upstream tracking ref is unavailable.",
        diagnosticCode: "git_remote_missing_upstream_tracking_ref")
    case .missingLocalObject:
      return ActionUnavailable(
        reason: "Create a commit before pushing or publishing this branch.",
        diagnosticCode: "git_remote_missing_local_object")
    case .busy:
      return ActionUnavailable(
        reason: "Another remote Git operation is already active for this repository.",
        diagnosticCode: "git_remote_operation_active")
    case .staleAuthority:
      return staleContext()
    case .unresolvedOutcome:
      return ActionUnavailable(
        reason: "Fetch the affected remote before another push or publish.",
        diagnosticCode: "git_remote_unresolved")
    case .unresolvedRemoteNotConfigured:
      return ActionUnavailable(
        reason: "The unresolved remote is no longer configured.",
        diagnosticCode: "git_remote_unresolved_remote_missing")
    }
  }

  public static func missingRepository() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No resolved local Git repository is available.",
      diagnosticCode: "git_remote_no_repository")
  }

  public static func remoteContext() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Network Git actions are unavailable for remote contexts.",
      diagnosticCode: "git_remote_remote_context")
  }

  public static func staleContext() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The repository changed or could not be read. Try again.",
      diagnosticCode: "git_remote_stale")
  }

  public static func remoteSelectionRequired() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Select one exact configured remote in the Git panel.",
      diagnosticCode: "git_remote_selection_required")
  }

  public static func remoteNotConfigured() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected remote is no longer configured.",
      diagnosticCode: "git_remote_not_configured")
  }

  public static func noUpstream() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No exact upstream is configured for the current branch.",
      diagnosticCode: "git_remote_no_upstream")
  }

  public static func upstreamConfigured() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The current branch already has an upstream.",
      diagnosticCode: "git_remote_upstream_configured")
  }

  public static func unknownAction() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The remote Git action is unknown.",
      diagnosticCode: "git_remote_unknown_action")
  }

  public static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Remote Git actions are not available yet.",
      diagnosticCode: "git_remote_runtime_missing")
  }

  private static func evaluator(resolve: @escaping Resolve) -> ActionAvailabilityEvaluator {
    { request, context in
      switch resolveAction(request, context: context, resolve: resolve) {
      case .accepted:
        return .available
      case .rejected(let unavailable):
        return .unavailable(unavailable)
      }
    }
  }

  private static func handler(
    resolve: @escaping Resolve,
    dispatch: @escaping Dispatch
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      switch resolveAction(request, context: context, resolve: resolve) {
      case .accepted(let action):
        return actionDispatchResult(request.id, await dispatch(action, context))
      case .rejected(let unavailable):
        return .unavailable(unavailable)
      }
    }
  }

  private static func resolveAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    resolve: Resolve
  ) -> GitRemoteSyncActionResolution {
    if let unavailable = baseUnavailable(context) { return .rejected(unavailable) }
    if let unavailable = payloadUnavailable(request) { return .rejected(unavailable) }
    return resolve(request, context)
  }

  private static func baseUnavailable(_ context: ActionContextSnapshot) -> ActionUnavailable? {
    // The repository comes from the focused pane, so only the focused pane can make it remote.
    if context.selectedPane?.kind == .sshTerminal,
      context.repo?.repositoryID.endpoint == nil || context.repo?.repositoryID.endpoint == .local
    {
      return remoteContext()
    }
    guard let repo = context.repo else { return missingRepository() }
    guard repo.contextGeneration != nil else { return staleContext() }
    return nil
  }

  private static func payloadUnavailable(_ request: ActionRequest) -> ActionUnavailable? {
    guard isRemoteSyncAction(request.id) else { return unknownAction() }
    guard ["git.fetch", "git.fetch_prune", "git.publish"].contains(request.id) else { return nil }
    guard let payload = request.payload["remote"] else { return nil }
    guard case .string(let value) = payload, !value.isEmpty,
      (try? GitRemoteName(value)) != nil
    else {
      return remoteSelectionRequired()
    }
    return nil
  }

  private static func isRemoteSyncAction(_ actionID: ActionID) -> Bool {
    switch actionID.rawValue {
    case "git.fetch", "git.fetch_prune", "git.fetch_all", "git.pull", "git.pull_merge",
      "git.pull_rebase", "git.push", "git.publish":
      true
    default: false
    }
  }

  private static func actionDispatchResult(
    _ actionID: ActionID, _ result: GitActionResult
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
}
