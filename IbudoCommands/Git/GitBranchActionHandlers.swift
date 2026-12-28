import Foundation
import IbudoCore

public struct GitBranchActionHandlers: Sendable {
  public let availability: ActionAvailabilityEvaluator
  public let openRenameCurrentBranchModal: ActionHandler
  public let openCheckoutRemoteBranchModal: ActionHandler
  public let createBranch: AsyncActionHandler
  public let renameCurrentBranch: AsyncActionHandler
  public let checkoutRemoteBranch: AsyncActionHandler
  public let switchBranch: AsyncActionHandler
  public let deleteBranch: AsyncActionHandler
  public let fastForwardBranch: AsyncActionHandler
  public let setUpstream: AsyncActionHandler
  public let unsetUpstream: AsyncActionHandler
  public let deleteRemoteBranch: AsyncActionHandler

  public init(
    availability: @escaping ActionAvailabilityEvaluator = Self.baseAvailability,
    mutationUnavailable:
      @escaping @MainActor @Sendable (
        ActionRequest, ActionContextSnapshot, ActionUnavailable
      ) -> Void = { _, _, _ in },
    openRenameCurrentBranchModal:
      @escaping @MainActor @Sendable (GitCurrentBranchTarget, ActionContextSnapshot) ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    openCheckoutRemoteBranchModal:
      @escaping @MainActor @Sendable (GitRemoteBranchTarget, ActionContextSnapshot) ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    createBranch:
      @escaping @MainActor @Sendable (GitCreateBranchTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    renameCurrentBranch:
      @escaping @MainActor @Sendable (GitRenameCurrentBranchTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    checkoutRemoteBranch:
      @escaping @MainActor @Sendable (
        GitRemoteBranchCheckoutTarget, ActionContextSnapshot
      ) async -> GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    switchBranch:
      @escaping @MainActor @Sendable (GitLocalBranchTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    deleteBranch:
      @escaping @MainActor @Sendable (
        GitLocalBranchDeleteTarget, ActionContextSnapshot, ActionDispatchConfirmation
      ) async -> ActionDispatchResult = { _, _, _ in
        .unavailable(unavailableRuntime())
      },
    fastForwardBranch:
      @escaping @MainActor @Sendable (GitLocalBranchTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    setUpstream:
      @escaping @MainActor @Sendable (GitSetBranchUpstreamTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    unsetUpstream:
      @escaping @MainActor @Sendable (GitLocalBranchTarget, ActionContextSnapshot) async ->
      GitActionResult = { _, _ in .unavailable(unavailableRuntime()) },
    deleteRemoteBranch:
      @escaping @MainActor @Sendable (
        GitRemoteBranchDeleteTarget, ActionContextSnapshot, ActionDispatchConfirmation
      ) async -> ActionDispatchResult = { _, _, _ in .unavailable(unavailableRuntime()) }
  ) {
    let resolvedAvailability = Self.combinedAvailability(availability)
    self.availability = resolvedAvailability
    self.openRenameCurrentBranchModal = Self.presentationAction(
      availability: resolvedAvailability,
      target: Self.currentTarget,
      operation: openRenameCurrentBranchModal
    )
    self.openCheckoutRemoteBranchModal = Self.presentationAction(
      availability: resolvedAvailability,
      target: Self.remotePresentationTarget,
      operation: openCheckoutRemoteBranchModal
    )
    self.createBranch = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.createTarget,
      mutationUnavailable: mutationUnavailable,
      operation: createBranch
    )
    self.renameCurrentBranch = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.renameTarget,
      mutationUnavailable: mutationUnavailable,
      operation: renameCurrentBranch
    )
    self.checkoutRemoteBranch = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.remoteCheckoutTarget,
      mutationUnavailable: mutationUnavailable,
      operation: checkoutRemoteBranch
    )
    self.switchBranch = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.localTarget,
      mutationUnavailable: mutationUnavailable,
      operation: switchBranch
    )
    self.fastForwardBranch = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.localTarget,
      mutationUnavailable: mutationUnavailable,
      operation: fastForwardBranch
    )
    self.setUpstream = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.setUpstreamTarget,
      mutationUnavailable: mutationUnavailable,
      operation: setUpstream
    )
    self.unsetUpstream = Self.mutationAction(
      availability: resolvedAvailability,
      target: Self.localTarget,
      mutationUnavailable: mutationUnavailable,
      operation: unsetUpstream
    )
    self.deleteBranch = { request, context, confirmation, _ in
      if case .none = confirmation {
        switch resolvedAvailability(request, context) {
        case .available:
          break
        case .unavailable(let unavailable), .hidden(let unavailable):
          mutationUnavailable(request, context, unavailable)
          return .unavailable(unavailable)
        }
      }
      guard let target = Self.deleteTarget(request, context) else {
        return .unavailable(Self.missingTarget())
      }
      return await deleteBranch(target, context, confirmation)
    }
    self.deleteRemoteBranch = { request, context, confirmation, _ in
      if case .none = confirmation {
        switch resolvedAvailability(request, context) {
        case .available:
          break
        case .unavailable(let unavailable), .hidden(let unavailable):
          mutationUnavailable(request, context, unavailable)
          return .unavailable(unavailable)
        }
      }
      guard let target = Self.deleteRemoteTarget(request, context) else {
        return .unavailable(Self.missingTarget())
      }
      return await deleteRemoteBranch(target, context, confirmation)
    }
  }

  public static let unavailable = GitBranchActionHandlers(
    availability: { request, context in
      switch baseAvailability(request, context) {
      case .available:
        .unavailable(unavailableRuntime())
      case .unavailable(let unavailable):
        .unavailable(unavailable)
      case .hidden(let unavailable):
        .hidden(unavailable)
      }
    }
  )

  public static let baseAvailability: ActionAvailabilityEvaluator = { request, context in
    guard let repo = context.repo else {
      if context.selectedPane?.kind == .sshTerminal {
        return .unavailable(remoteGitUnavailable())
      }
      return .unavailable(missingResolvedRepo())
    }
    guard repo.contextGeneration != nil else {
      return .unavailable(staleContext())
    }
    guard let repositoryID = stringPayload("repository_id", request) else {
      return .unavailable(missingTarget())
    }
    guard payloadRoot(repositoryID, matches: repo.repositoryID) else {
      return .unavailable(repositoryMismatch())
    }
    if explicitNameIsInvalid(request) {
      return .unavailable(invalidExplicitName())
    }
    if refKindIsInvalid(request) {
      return .unavailable(wrongRefKind())
    }
    guard validTarget(request, context) else {
      return .unavailable(missingTarget())
    }
    return .available
  }

  public static func missingResolvedRepo() -> ActionUnavailable {
    GitActionHandlers.missingResolvedRepo()
  }

  public static func staleContext() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The repository changed or could not be read. Try again.",
      diagnosticCode: "stale_git_branch_context"
    )
  }

  public static func repositoryMismatch() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch belongs to a different repository.",
      diagnosticCode: "git_branch_repository_mismatch"
    )
  }

  public static func remoteGitUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Branch actions are unavailable for remote Git contexts.",
      diagnosticCode: "git_branch_remote_unavailable"
    )
  }

  public static func detachedHead() -> ActionUnavailable {
    ActionUnavailable(
      reason: "This action requires an attached current branch.",
      diagnosticCode: "git_branch_detached_head"
    )
  }

  public static func currentBranch() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch is already current.",
      diagnosticCode: "git_branch_already_current"
    )
  }

  public static func wrongRefKind() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected ref has the wrong branch kind.",
      diagnosticCode: "git_branch_wrong_ref_kind"
    )
  }

  public static func mutationPending() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Another branch mutation is already pending for this repository.",
      diagnosticCode: "git_branch_mutation_pending"
    )
  }

  public static func otherWorktree() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch is checked out in another worktree.",
      diagnosticCode: "git_branch_other_worktree"
    )
  }

  public static func invalidExplicitName() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A valid explicit branch name is required.",
      diagnosticCode: "git_branch_name_invalid"
    )
  }

  public static func noUpstream() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch has no upstream.",
      diagnosticCode: "git_branch_upstream_missing"
    )
  }

  public static func upstreamGone() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch's upstream no longer exists.",
      diagnosticCode: "git_branch_upstream_gone"
    )
  }

  public static func fastForwardDiverged() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch has diverged from its upstream and cannot be fast-forwarded.",
      diagnosticCode: "git_branch_fast_forward_diverged"
    )
  }

  public static func remoteDefaultBranch() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The remote's default branch cannot be deleted from here.",
      diagnosticCode: "git_branch_remote_default"
    )
  }

  public static func nothingToFastForward() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The selected branch has nothing to fast-forward.",
      diagnosticCode: "git_branch_fast_forward_not_needed"
    )
  }

  public static func nameCollision() -> ActionUnavailable {
    ActionUnavailable(
      reason: "A local branch with the submitted name already exists.",
      diagnosticCode: "git_branch_name_collision"
    )
  }

  public static func missingTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The branch action target is missing or invalid.",
      diagnosticCode: "missing_git_branch_target"
    )
  }

  public static func unavailableRuntime() -> ActionUnavailable {
    GitActionHandlers.unavailableRuntime()
  }

  private static func combinedAvailability(
    _ availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      switch baseAvailability(request, context) {
      case .available:
        return availability(request, context)
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      case .hidden(let unavailable):
        return .hidden(unavailable)
      }
    }
  }

  private static func presentationAction<Target: Sendable>(
    availability: @escaping ActionAvailabilityEvaluator,
    target: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> Target?,
    operation:
      @escaping @MainActor @Sendable (Target, ActionContextSnapshot) -> GitActionResult
  ) -> ActionHandler {
    { request, context, _ in
      if let rejection = rejection(availability(request, context)) {
        return rejection
      }
      guard let target = target(request, context) else {
        return .unavailable(missingTarget())
      }
      guard Thread.isMainThread else {
        return .failed(offMainThreadFailure(request.id))
      }
      return dispatch(
        request.id,
        MainActor.assumeIsolated {
          operation(target, context)
        }
      )
    }
  }

  private static func mutationAction<Target: Sendable>(
    availability: @escaping ActionAvailabilityEvaluator,
    target: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> Target?,
    mutationUnavailable:
      @escaping @MainActor @Sendable (
        ActionRequest, ActionContextSnapshot, ActionUnavailable
      ) -> Void,
    operation:
      @escaping @MainActor @Sendable (Target, ActionContextSnapshot) async -> GitActionResult
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      switch availability(request, context) {
      case .available:
        break
      case .unavailable(let unavailable), .hidden(let unavailable):
        mutationUnavailable(request, context, unavailable)
        return .unavailable(unavailable)
      }
      guard let target = target(request, context) else {
        return .unavailable(missingTarget())
      }
      return dispatch(request.id, await operation(target, context))
    }
  }

  private static func createTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitCreateBranchTarget? {
    guard let repositoryID = repositoryID(request, context),
      let name = stringPayload("name", request)
    else {
      return nil
    }
    return GitCreateBranchTarget(repositoryID: repositoryID, name: name)
  }

  private static func currentTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitCurrentBranchTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = localRefPayload("current_full_ref_name", request)
    else {
      return nil
    }
    return GitCurrentBranchTarget(repositoryID: repositoryID, fullRefName: fullRefName)
  }

  private static func renameTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitRenameCurrentBranchTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = localRefPayload("current_full_ref_name", request),
      let newName = stringPayload("new_name", request)
    else {
      return nil
    }
    return GitRenameCurrentBranchTarget(
      repositoryID: repositoryID,
      currentFullRefName: fullRefName,
      newName: newName
    )
  }

  private static func remotePresentationTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitRemoteBranchTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = remoteRefPayload("remote_full_ref_name", request),
      let proposedLocalName = stringPayload("proposed_local_name", request)
    else {
      return nil
    }
    return GitRemoteBranchTarget(
      repositoryID: repositoryID,
      fullRefName: fullRefName,
      proposedLocalName: proposedLocalName
    )
  }

  private static func remoteCheckoutTarget(
    _ request: ActionRequest, _ context: ActionContextSnapshot
  ) -> GitRemoteBranchCheckoutTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = remoteRefPayload("remote_full_ref_name", request),
      let localName = stringPayload("local_name", request)
    else {
      return nil
    }
    return GitRemoteBranchCheckoutTarget(
      repositoryID: repositoryID,
      remoteFullRefName: fullRefName,
      localName: localName
    )
  }

  private static func localTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitLocalBranchTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = localRefPayload("full_ref_name", request)
    else {
      return nil
    }
    return GitLocalBranchTarget(repositoryID: repositoryID, fullRefName: fullRefName)
  }

  private static func setUpstreamTarget(
    _ request: ActionRequest, _ context: ActionContextSnapshot
  ) -> GitSetBranchUpstreamTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = localRefPayload("full_ref_name", request),
      let upstream = remoteRefPayload("upstream_full_ref_name", request)
    else {
      return nil
    }
    return GitSetBranchUpstreamTarget(
      repositoryID: repositoryID, fullRefName: fullRefName, upstreamFullRefName: upstream)
  }

  private static func deleteTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitLocalBranchDeleteTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = localRefPayload("full_ref_name", request),
      let rawObjectID = stringPayload("object_id", request),
      let objectID = try? GitObjectID(rawObjectID)
    else {
      return nil
    }
    return GitLocalBranchDeleteTarget(
      repositoryID: repositoryID,
      fullRefName: fullRefName,
      objectID: objectID
    )
  }

  private static func deleteRemoteTarget(
    _ request: ActionRequest, _ context: ActionContextSnapshot
  ) -> GitRemoteBranchDeleteTarget? {
    guard let repositoryID = repositoryID(request, context),
      let fullRefName = remoteRefPayload("full_ref_name", request),
      let rawObjectID = stringPayload("object_id", request),
      let objectID = try? GitObjectID(rawObjectID)
    else {
      return nil
    }
    return GitRemoteBranchDeleteTarget(
      repositoryID: repositoryID, fullRefName: fullRefName, objectID: objectID)
  }

  private static func validTarget(_ request: ActionRequest, _ context: ActionContextSnapshot) -> Bool {
    switch request.id.rawValue {
    case GitBranchActionID.createBranch.rawValue:
      createTarget(request, context) != nil
    case GitBranchActionID.openRenameCurrentBranchModal.rawValue:
      currentTarget(request, context) != nil
    case GitBranchActionID.renameCurrentBranch.rawValue:
      renameTarget(request, context) != nil
    case GitBranchActionID.openCheckoutRemoteBranchModal.rawValue:
      remotePresentationTarget(request, context) != nil
    case GitBranchActionID.checkoutRemoteBranch.rawValue:
      remoteCheckoutTarget(request, context) != nil
    case GitBranchActionID.switchBranch.rawValue,
      GitBranchActionID.fastForwardBranch.rawValue,
      GitBranchActionID.unsetUpstream.rawValue:
      localTarget(request, context) != nil
    case GitBranchActionID.setUpstream.rawValue:
      setUpstreamTarget(request, context) != nil
    case GitBranchActionID.deleteBranch.rawValue:
      deleteTarget(request, context) != nil
    case GitBranchActionID.deleteRemoteBranch.rawValue:
      deleteRemoteTarget(request, context) != nil
    default:
      false
    }
  }

  private static func explicitNameIsInvalid(_ request: ActionRequest) -> Bool {
    let key: String?
    switch request.id.rawValue {
    case GitBranchActionID.createBranch.rawValue:
      key = "name"
    case GitBranchActionID.renameCurrentBranch.rawValue:
      key = "new_name"
    case GitBranchActionID.checkoutRemoteBranch.rawValue:
      key = "local_name"
    default:
      key = nil
    }
    guard let key else { return false }
    guard case .string(let name) = request.payload[key] else { return true }
    return obviousInvalidBranchName(name)
  }

  private static func obviousInvalidBranchName(_ name: String) -> Bool {
    guard !name.isEmpty, !name.hasPrefix("-"), name != "@" else { return true }
    guard
      name.unicodeScalars.first.map({ !CharacterSet.whitespacesAndNewlines.contains($0) })
        == true,
      name.unicodeScalars.last.map({ !CharacterSet.whitespacesAndNewlines.contains($0) })
        == true
    else {
      return true
    }
    if name.contains("..") || name.contains("@{") || name.contains("//") {
      return true
    }
    if name.hasPrefix("/") || name.hasSuffix("/") || name.hasSuffix(".") {
      return true
    }
    let forbidden = CharacterSet(charactersIn: "~^:?*[\\")
    if name.unicodeScalars.contains(where: {
      forbidden.contains($0) || $0.value <= 0x20 || $0.value == 0x7f
    }) {
      return true
    }
    return name.split(separator: "/", omittingEmptySubsequences: false).contains { component in
      component.hasPrefix(".") || component.hasSuffix(".lock")
    }
  }

  private static func refKindIsInvalid(_ request: ActionRequest) -> Bool {
    let key: String
    let prefix: String
    switch request.id.rawValue {
    case GitBranchActionID.openRenameCurrentBranchModal.rawValue,
      GitBranchActionID.renameCurrentBranch.rawValue:
      key = "current_full_ref_name"
      prefix = "refs/heads/"
    case GitBranchActionID.openCheckoutRemoteBranchModal.rawValue,
      GitBranchActionID.checkoutRemoteBranch.rawValue:
      key = "remote_full_ref_name"
      prefix = "refs/remotes/"
    case GitBranchActionID.switchBranch.rawValue,
      GitBranchActionID.deleteBranch.rawValue,
      GitBranchActionID.fastForwardBranch.rawValue,
      GitBranchActionID.unsetUpstream.rawValue:
      key = "full_ref_name"
      prefix = "refs/heads/"
    case GitBranchActionID.deleteRemoteBranch.rawValue:
      key = "full_ref_name"
      prefix = "refs/remotes/"
    case GitBranchActionID.setUpstream.rawValue:
      return refIsInvalid("full_ref_name", prefix: "refs/heads/", request)
        || refIsInvalid("upstream_full_ref_name", prefix: "refs/remotes/", request)
    default:
      return false
    }
    guard case .string(let value) = request.payload[key], !value.isEmpty else {
      return false
    }
    return !value.hasPrefix(prefix)
  }

  private static func refIsInvalid(_ key: String, prefix: String, _ request: ActionRequest) -> Bool {
    guard case .string(let value) = request.payload[key], !value.isEmpty else { return false }
    return !value.hasPrefix(prefix)
  }

  private static func repositoryID(_ request: ActionRequest, _ context: ActionContextSnapshot) -> GitRepositoryID? {
    guard let root = stringPayload("repository_id", request), let repositoryID = context.repo?.repositoryID,
      payloadRoot(root, matches: repositoryID) else { return nil }
    return repositoryID
  }

  /// The payload carries an identity's already-resolved root. Resolving it again is not stable:
  /// Foundation strips `/private`, so `/private/tmp/repo` would no longer match its own identity.
  private static func payloadRoot(_ root: String, matches repositoryID: GitRepositoryID) -> Bool {
    GitRepositoryPath.lexicalRoot(root) == repositoryID.root
  }

  private static func localRefPayload(_ key: String, _ request: ActionRequest) -> String? {
    guard let value = stringPayload(key, request), value.hasPrefix("refs/heads/") else {
      return nil
    }
    return value
  }

  private static func remoteRefPayload(_ key: String, _ request: ActionRequest) -> String? {
    guard let value = stringPayload(key, request), value.hasPrefix("refs/remotes/") else {
      return nil
    }
    return value
  }

  private static func stringPayload(_ key: String, _ request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key], !value.isEmpty else {
      return nil
    }
    return value
  }

  private static func rejection(_ availability: ActionAvailability) -> ActionDispatchResult? {
    switch availability {
    case .available:
      nil
    case .unavailable(let unavailable), .hidden(let unavailable):
      .unavailable(unavailable)
    }
  }

  private static func dispatch(
    _ actionID: ActionID,
    _ result: GitActionResult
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

  private static func offMainThreadFailure(_ actionID: ActionID) -> ActionDispatchFailure {
    let message = "Git branch actions must run on the main thread."
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .git,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: "git_branch_off_main_thread"
      )
    )
  }
}
