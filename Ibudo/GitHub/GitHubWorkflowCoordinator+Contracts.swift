import IbudoCommands
import IbudoCore
import IbudoServices

@MainActor
protocol GitHubWorkflowExecuting: AnyObject {
  func openCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation
  ) -> GitActionResult
  func resolveCreateSubmission(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreateSubmissionInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection?
  func ownerRetryAuthority(formID: String, targetID: String) -> GitHubWorkflowCoordinator.WorkflowAuthority?
  func invalidateCreateSubmission(_ formID: String)
  func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult
  func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization?
  func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization?
  /// Nil when this is no longer the pull request the sheet showed; throws when GitHub could not be
  /// read.
  func prepareMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePreparationInvocation
  ) async throws -> GitHubWorkflowCoordinator.WorkflowMergeAuthorization?
  func presentConfirmation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowConfirmationInvocation)
  func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult
  func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult
  func openMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation
  ) -> GitActionResult
  func merge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult
  func cancelCheckout(repositoryID: GitRepositoryID)
  func cancelActiveMutations()
  func terminatePresentations() async -> Bool
}

extension GitHubWorkflowExecuting {
  func ownerRetryAuthority(formID: String, targetID: String) -> GitHubWorkflowCoordinator.WorkflowAuthority? { nil }
  func cancelCheckout(repositoryID: GitRepositoryID) {}
}

enum GitHubWorkflowExecutorBindingError: Error, Equatable {
  case unbound
  case alreadyBound
}

@MainActor
final class GitHubWorkflowExecutorReference {
  private var boundExecutor: (any GitHubWorkflowExecuting)?

  var isBound: Bool { boundExecutor != nil }

  var executor: any GitHubWorkflowExecuting {
    guard let boundExecutor else {
      preconditionFailure("GitHub workflow executor used before binding")
    }
    return boundExecutor
  }

  func bindProduction(_ executor: GitHubProductionWorkflowCoordinator) {
    precondition(boundExecutor == nil)
    boundExecutor = executor
  }

  func bind(_ executor: any GitHubWorkflowExecuting) throws {
    guard boundExecutor == nil else {
      throw GitHubWorkflowExecutorBindingError.alreadyBound
    }
    boundExecutor = executor
  }

  func requireBound() throws {
    guard isBound else { throw GitHubWorkflowExecutorBindingError.unbound }
  }
}

extension GitHubWorkflowCoordinator {

  static let mutationActionIDs: Set<ActionID> = [
    "github.open_create_pull_request_modal",
    "github.create_pull_request",
    "github.checkout_pull_request",
    "github.close_pull_request",
    "github.open_merge_pull_request_modal",
    "github.merge_pull_request",
  ]

  enum CreateCapability: Equatable, Sendable {
    case requiresPublishedHeadSelection(
      localFullRef: String, localHeadObjectID: GitObjectID)
    case confirmedNoCurrent(
      GitHubCurrentBranchQueryIdentity,
      selectedRemote: GitHubCreateRemoteObservation?,
      liveHead: GitHubCreateHeadObservation?)
    case requiresSelectedBaseValidation(GitHubCurrentBranchQueryIdentity)
  }

  struct WorkflowAuthority: Equatable, Sendable {
    let binding: GitHubRepositoryBinding
    let currentQuery: GitHubCurrentBranchQueryIdentity?
    let pullRequest: GitHubPullRequestSummary?
    let createCapability: CreateCapability?
    let metadata: GitHubRepositoryMetadata?
    let workspaceTabID: WorkspaceTabID?
    let localFullRef: String?
    let localHeadObjectID: GitObjectID?
    let workingTreeDirty: Bool
    let publishedUpstream: GitHubPublishedUpstream?
    let mergeAuthority: GitHubPullRequestMergeAuthority?

    init(
      binding: GitHubRepositoryBinding,
      currentQuery: GitHubCurrentBranchQueryIdentity?,
      pullRequest: GitHubPullRequestSummary?,
      createCapability: CreateCapability?,
      metadata: GitHubRepositoryMetadata? = nil,
      workspaceTabID: WorkspaceTabID? = nil,
      localFullRef: String? = nil,
      localHeadObjectID: GitObjectID? = nil,
      workingTreeDirty: Bool = false,
      publishedUpstream: GitHubPublishedUpstream? = nil,
      mergeAuthority: GitHubPullRequestMergeAuthority? = nil
    ) {
      self.binding = binding
      self.currentQuery = currentQuery
      self.pullRequest = pullRequest
      self.createCapability = createCapability
      self.metadata = metadata
      self.workspaceTabID = workspaceTabID
      self.localFullRef = localFullRef
      self.localHeadObjectID = localHeadObjectID
      self.workingTreeDirty = workingTreeDirty
      self.publishedUpstream = publishedUpstream
      self.mergeAuthority = mergeAuthority
    }
  }

  struct WorkflowPresentationInvocation: Sendable {
    let targetID: String
    let authority: WorkflowAuthority
    let context: ActionContextSnapshot?

    init(
      targetID: String, authority: WorkflowAuthority,
      context: ActionContextSnapshot? = nil
    ) {
      self.targetID = targetID
      self.authority = authority
      self.context = context
    }
  }

  /// Opening the Create sheet needs only the binding. `prepare` runs in the sheet's loading step.
  struct WorkflowCreatePresentationInvocation: Sendable {
    let targetID: String
    let binding: GitHubRepositoryBinding
    let localFullRef: String?
    let context: ActionContextSnapshot?
    let prepare: @MainActor @Sendable () async -> CreatePreparation
  }

  enum CreatePreparation: Sendable {
    case ready(WorkflowAuthority)
    case failed(String)
  }

  struct WorkflowMergePresentationInvocation: Sendable {
    let targetID: String
    let authority: WorkflowAuthority
    let context: ActionContextSnapshot?
    let prepare: @MainActor @Sendable () async -> WorkflowAuthority?
  }

  struct WorkflowCreateSubmissionInvocation: Sendable {
    let targetID: String
    let formID: String
    let authority: WorkflowAuthority
  }

  struct WorkflowCreateRemoteSelection: Equatable, Sendable {
    let remote: GitHubCreateRemoteObservation
    let headFullRef: String
    let baseRefName: String?

    init(
      remote: GitHubCreateRemoteObservation, headFullRef: String,
      baseRefName: String? = nil
    ) {
      self.remote = remote
      self.headFullRef = headFullRef
      self.baseRefName = baseRefName
    }
  }

  struct WorkflowCloseAuthorization: Equatable, Sendable {
    let binding: GitHubCloseConfirmationBinding
    let confirmationID: GitHubConfirmationID
  }

  struct WorkflowMergeAuthorization: Equatable, Sendable {
    let binding: GitHubMergeConfirmationBinding
    let confirmationID: GitHubConfirmationID
  }

  struct WorkflowMergePreparationInvocation: Sendable {
    let targetID: String
    let formID: String
    let authority: WorkflowAuthority
  }

  enum WorkflowMutationAuthorization: Equatable, Sendable {
    case checkout(GitHubCheckoutAuthorization)
    case close(WorkflowCloseAuthorization)
    case merge(WorkflowMergeAuthorization)
  }

  enum ConfirmationConsequence: Equatable, Sendable {
    case checkout
    case close
    case merge
  }

  struct WorkflowConfirmationInvocation: Sendable {
    let targetID: String
    let authority: WorkflowAuthority
    let consequence: ConfirmationConsequence
    let prompt: ActionConfirmationPrompt
    let context: ActionContextSnapshot?

    init(
      targetID: String, authority: WorkflowAuthority,
      consequence: ConfirmationConsequence,
      prompt: ActionConfirmationPrompt,
      context: ActionContextSnapshot? = nil
    ) {
      self.targetID = targetID
      self.authority = authority
      self.consequence = consequence
      self.prompt = prompt
      self.context = context
    }
  }

  struct WorkflowMutationInvocation: Sendable {
    let targetID: String
    let authority: WorkflowAuthority
    let formID: String?
    let confirmationID: String?
    let authorization: WorkflowMutationAuthorization?
    let operationID: String
    let publishOperationState: @MainActor @Sendable () async -> Void
  }

  struct WorkflowMutationResult: Sendable {
    let dispatchResult: GitActionResult
    let outcome: GitHubMutationOutcome
    let diagnosticCode: String?
    /// The full reason for Activity, when the dialog shows a shortened one.
    let activityMessage: String?

    init(
      dispatchResult: GitActionResult, outcome: GitHubMutationOutcome,
      diagnosticCode: String? = nil, activityMessage: String? = nil
    ) {
      self.dispatchResult = dispatchResult
      self.outcome = outcome
      self.diagnosticCode = diagnosticCode
      self.activityMessage = activityMessage
    }

    /// GitHub refused the request, so nothing was applied.
    static func refused(_ subject: String, reason: String, diagnosticCode: String) -> Self {
      let reason = SensitiveDataRedaction().sanitizeNotificationText(reason)
      let isCut = reason.count > 200
      // Another sentence can follow this one.
      let end = isCut ? "…" : reason.last.map { ".!?".contains($0) } == true ? "" : "."
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(reason: "\(subject): \(reason.prefix(200))\(end)", diagnosticCode: diagnosticCode)),
        outcome: .notApplied, diagnosticCode: diagnosticCode,
        activityMessage: "\(subject): \(reason)")
    }
  }

  enum TargetSlice: Equatable, Sendable {
    case repository
    case current
    case list(GitHubPullRequestListSelection)
  }

  struct Target: Equatable, Sendable {
    let id: String
    let localRepositoryID: GitRepositoryID
    let contextGeneration: Int
    let workspaceTabID: WorkspaceTabID
    let binding: GitHubRepositoryBinding?
    let currentQuery: GitHubCurrentBranchQueryIdentity?
    var pullRequest: GitHubPullRequestSummary?
    let localFullRef: String?
    let localHeadObjectID: GitObjectID?
    let workingTreeDirty: Bool
    let publishedUpstream: GitHubPublishedUpstream?
    let slice: TargetSlice

    var supportsCurrentBranchFilter: Bool {
      localFullRef != nil && localHeadObjectID != nil && publishedUpstream != nil
    }
  }

  typealias ResolveRepository =
    @Sendable (String) async throws -> GitHubResolvedRepository
  typealias ReconcileUnresolved =
    @Sendable (GitHubDurableUnresolvedMutation) async -> GitHubMutationOutcome?
  typealias ResolvePublishedHead =
    @Sendable (GitRepositoryID, GitHubPublishedUpstream) async throws -> GitHubHeadRefIdentity
  typealias ObserveCreateHead =
    @Sendable (WorkflowCreateRemoteSelection) async throws -> GitHubCreateHeadObservation
  typealias ResolveMergeAuthority =
    @Sendable (GitHubResolvedRepository, Int, String?) async throws ->
    GitHubPullRequestMergeAuthority
  typealias ReadPullRequest =
    @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestSummary

  static func checkoutContext(
    targetID: String, target: Target, authority: WorkflowAuthority
  ) -> GitHubCheckoutLiveContext? {
    guard let summary = authority.pullRequest,
      let localHeadObjectID = target.localHeadObjectID,
      let presentation = try? GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: targetID,
        contextGeneration: target.contextGeneration)
    else { return nil }
    return GitHubCheckoutLiveContext(
      presentation: presentation, localRepositoryID: target.localRepositoryID,
      localFullRef: target.localFullRef, localHeadObjectID: localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty)
  }

  static func closeBinding(
    targetID: String, target: Target, authority: WorkflowAuthority
  ) -> GitHubCloseConfirmationBinding? {
    guard let summary = authority.pullRequest,
      let presentation = try? GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: targetID,
        contextGeneration: target.contextGeneration)
    else { return nil }
    return GitHubCloseConfirmationBinding(presentation: presentation)
  }

  static func confirmationPrompt(
    id: String, authority: WorkflowAuthority, consequence: ConfirmationConsequence,
    authorization: WorkflowMutationAuthorization
  ) -> ActionConfirmationPrompt {
    if consequence == .checkout {
      guard case .checkout(let checkout) = authorization else {
        preconditionFailure("Unexpected checkout confirmation")
      }
      let presentation = checkout.context.presentation
      let repository =
        "\(presentation.pullRequestID.repositoryID.host)/\(presentation.pullRequestID.repositoryID.nameWithOwner)"
      var lines = [
        "Repo: \(repository)",
        "Number: #\(presentation.pullRequestID.number)",
        "Title: \(presentation.title)",
      ]
      if checkout.context.workingTreeDirty {
        lines.append("Notice: Git may refuse because the working tree has local changes.")
      }
      return ActionConfirmationPrompt(
        id: id, title: "Checkout Pull Request",
        message: lines.joined(separator: "\n"),
        destructive: true)
    }
    let presentation: GitHubPullRequestPresentationIdentity
    let title: String
    let messageLead: String
    let consequenceDescription: String
    switch authorization {
    case .close(let close):
      presentation = close.binding.presentation
      let repository =
        "\(presentation.pullRequestID.repositoryID.host)/\(presentation.pullRequestID.repositoryID.nameWithOwner)"
      let headRepository =
        presentation.headRepositoryID.map {
          "\($0.host)/\($0.nameWithOwner)"
        } ?? "deleted fork"
      return ActionConfirmationPrompt(
        id: id, title: "Close Pull Request",
        message: [
          "Repo: \(repository)",
          "Number: #\(presentation.pullRequestID.number)",
          "Title: \(presentation.title)",
          "Base: \(presentation.baseRefName)",
          "Head: \(headRepository):\(presentation.headRefName)",
        ].joined(separator: "\n"),
        destructive: true)
    case .merge(let merge):
      presentation = merge.binding.presentation
      title = "Confirm Merge"
      messageLead = "\(title) for"
      let cleanup = merge.binding.cleanup.requested.map(\.rawValue).joined(separator: ", ")
      let merges =
        merge.binding.consequence == .deferred
        ? "Add this pull request to the merge queue" : "Merge this pull request"
      consequenceDescription =
        cleanup.isEmpty ? "\(merges)." : "\(merges), then perform cleanup: \(cleanup)."
    case .checkout:
      preconditionFailure("Unexpected checkout confirmation")
    }
    let repository =
      "\(presentation.pullRequestID.repositoryID.host)/\(presentation.pullRequestID.repositoryID.nameWithOwner)"
    let headRepository =
      presentation.headRepositoryID.map {
        "\($0.host)/\($0.nameWithOwner)"
      } ?? "deleted fork"
    return ActionConfirmationPrompt(
      id: id, title: title,
      message:
        "\(messageLead) \(repository) pull request #\(presentation.pullRequestID.number) \"\(presentation.title)\". Base: \(presentation.baseRefName). Head: \(headRepository):\(presentation.headRefName) @ \(presentation.headObjectID.rawValue). Consequence: \(consequenceDescription)",
      destructive: true)
  }

  static func projectedPullRequest(
    target: Target, repository: GitHubRepositoryModel
  ) -> GitHubPullRequestSummary? {
    switch target.slice {
    case .repository:
      return nil
    case .current:
      // Like a list row, a target that exists outlives a read that failed or still runs.
      guard repository.current.source == .runtime,
        let current = repository.current.value ?? nil, current.id == target.pullRequest?.id
      else { return nil }
      return current
    case .list(let selection):
      guard repository.selectedList == selection,
        let projection = repository.lists[selection]
      else { return nil }
      return projection.value?.first(where: { $0.id == target.pullRequest?.id })
    }
  }

  static func accepted<Value>(
    _ projection: GitHubProjection<Value>, runtimeRequired: Bool
  ) -> Bool {
    guard projection.refreshState == .accepted, projection.lastError == nil,
      projection.source != nil
    else { return false }
    return !runtimeRequired || (projection.freshness == .fresh && projection.source == .runtime)
  }

  static func dispatch(_ actionID: ActionID, _ result: GitActionResult) -> ActionDispatchResult {
    switch result {
    case .succeeded: .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable): .unavailable(unavailable)
    case .failed(let failure): .failed(failure)
    }
  }

  static func staleAuthorityReason() -> ActionUnavailable {
    ActionUnavailable(
      reason: "This GitHub information is out of date. Sync and try again.",
      diagnosticCode: "stale_github_authority")
  }

  static func gitHubUnreadableReason() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Could not read the latest state from GitHub, so nothing was changed. Try again.",
      diagnosticCode: "github_unreadable")
  }

  static func currentBranchUnavailableReason() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The current branch has no published upstream.",
      diagnosticCode: "github_current_branch_unavailable")
  }

  static func terminationUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "GitHub actions are unavailable while ibùdó is terminating.",
      diagnosticCode: "github_terminating")
  }

  static func restorationUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "GitHub operation restoration is unavailable.",
      diagnosticCode: "github_restoration_failed")
  }

  static func readUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "GitHub pull requests could not be refreshed.",
      diagnosticCode: "github_refresh_failed")
  }

  static func syncUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "GitHub Sync is blocked by an unfinished operation.",
      diagnosticCode: "github_sync_excluded")
  }
}

extension GitHubWorkflowCoordinator {
  static func localIdentity(
    _ snapshot: GitRepositorySnapshot?
  ) -> (
    fullRef: String?, objectID: GitObjectID, workingTreeDirty: Bool,
    upstream: GitHubPublishedUpstream?
  )? {
    guard let snapshot else { return nil }
    let workingTreeDirty = snapshot.workingTree.isDirtyForStashMutation
    if snapshot.branch.isDetached {
      guard let detachedHeadOID = snapshot.branch.detachedHeadOID,
        let objectID = try? GitObjectID(detachedHeadOID)
      else { return nil }
      return (nil, objectID, workingTreeDirty, nil)
    }
    guard
      let name = snapshot.branch.currentName,
      let branch = snapshot.branches.first(where: {
        $0.kind == .local && $0.fullRefName == "refs/heads/\(name)"
      })
    else { return nil }
    let upstream: GitHubPublishedUpstream?
    if let upstreamFullRef = branch.upstreamFullRefName,
      let remote = snapshot.branches.first(where: {
        $0.kind == .remoteTracking && $0.fullRefName == upstreamFullRef
      }),
      let remoteName = remote.remoteName
    {
      upstream = try? GitHubPublishedUpstream(
        remoteName: remoteName, remoteTrackingFullRef: remote.fullRefName,
        headFullRef: "refs/heads/\(remote.localName)",
        remoteTrackingObjectID: remote.objectID)
    } else {
      upstream = nil
    }
    return (
      branch.fullRefName, branch.objectID, workingTreeDirty,
      upstream
    )
  }

  static func actionCompatible(_ actionID: ActionID, target: Target) -> Bool {
    switch actionID.rawValue {
    case "github.refresh_pull_requests", "github.select_pull_request_list":
      if case .repository = target.slice { return target.pullRequest == nil }
    case "github.open_create_pull_request_modal", "github.create_pull_request":
      if case .repository = target.slice { return target.pullRequest == nil }
    case "github.open_pull_request", "github.copy_pull_request_url",
      "github.checkout_pull_request",
      "github.close_pull_request", "github.open_merge_pull_request_modal",
      "github.merge_pull_request":
      return target.pullRequest != nil
    default:
      break
    }
    return false
  }

  static func actionID(for kind: GitHubOperationKind) -> ActionID {
    switch kind {
    case .create: "github.create_pull_request"
    case .close: "github.close_pull_request"
    case .merge: "github.merge_pull_request"
    }
  }

  static func failureClass(_ error: Error) -> GitHubFailureClass {
    guard let error = error as? GitHubServiceError else { return .pullRequestUnavailable }
    switch error {
    case .unsupportedNetworkConfiguration: return .unsupportedNetworkConfiguration
    case .environmentUnavailable: return .environmentUnavailable
    case .executableMissing: return .executableMissing
    case .repositoryUnresolved: return .repositoryUnresolved
    case .repositoryAmbiguous: return .repositoryAmbiguous
    case .authenticationRequired: return .authenticationRequired
    case .malformedOutput: return .malformedOutput
    case .timeout: return .timeout
    case .unreachable: return .unreachable
    case .cancelled: return .cancelled
    case .commandFailed: return .pullRequestUnavailable
    case .mergeQueueAuthorityUnavailable: return .mergeQueueAuthorityUnavailable
    }
  }
}
