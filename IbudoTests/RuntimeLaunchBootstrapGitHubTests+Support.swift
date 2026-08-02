import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

@testable import IbudoAppShell

enum GitHubRuntimeTestError: Error { case unexpectedRead }

final class GitHubTraceLineProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  func append(_ line: String) {
    lock.withLock { lines.append(line) }
  }

  var text: String {
    lock.withLock { lines.joined(separator: "\n") }
  }
}

extension RuntimeLaunchBootstrapGitHubTests {
  static func confirmationPrompt(_ result: ActionDispatchResult) throws
    -> ActionConfirmationPrompt
  {
    guard case .requiresConfirmation(let prompt) = result else {
      throw GitHubRuntimeTestError.unexpectedRead
    }
    return prompt
  }
}

struct GitHubPreparedAuthority {
  let context: GitFocusedRepoContext
  let binding: GitHubRepositoryBinding
  let query: GitHubCurrentBranchQueryIdentity
  let targetID: String
}

actor GitHubNetworkReadProbe {
  private var count = 0

  func record() {
    count += 1
  }

  func readCount() -> Int {
    count
  }
}

actor GitHubSyncOrderProbe {
  private var events: [String] = []

  func record(_ event: String) { events.append(event) }
  func snapshot() -> [String] { events }
}

actor GitHubCurrentQueryProbe {
  private var captured: GitHubCurrentBranchQueryIdentity?
  private var result: GitHubPullRequestSummary?

  func record(_ query: GitHubCurrentBranchQueryIdentity) {
    captured = query
  }

  func query() -> GitHubCurrentBranchQueryIdentity? {
    captured
  }

  func read(_ query: GitHubCurrentBranchQueryIdentity) -> GitHubPullRequestSummary? {
    captured = query
    return result
  }

  func setResult(_ result: GitHubPullRequestSummary?) {
    self.result = result
  }
}

actor GitHubCancellableReadProbe {
  private var started = false
  private var cancelled = false

  func block() async throws -> GitHubResolvedRepository {
    started = true
    return try await withTaskCancellationHandler {
      try await Task.sleep(for: .seconds(3_600))
      throw GitHubRuntimeTestError.unexpectedRead
    } onCancel: {
      Task { await self.recordCancellation() }
    }
  }

  func waitUntilStarted() async {
    while !started { await Task.yield() }
  }

  func waitUntilCancelled() async {
    while !cancelled { await Task.yield() }
  }

  private func recordCancellation() {
    cancelled = true
  }
}

@MainActor
final class GitHubWorkflowHookProbe {
  private(set) var actionIDs: [ActionID] = []
  private(set) var authorities: [GitHubWorkflowCoordinator.WorkflowAuthority] = []
  private(set) var mutationInvocations: [GitHubWorkflowCoordinator.WorkflowMutationInvocation] = []
  private let mutationOutcome: GitHubMutationOutcome

  init(mutationOutcome: GitHubMutationOutcome = .applied) {
    self.mutationOutcome = mutationOutcome
  }

  var hooks: GitHubWorkflowCoordinator.WorkflowHooks {
    GitHubWorkflowCoordinator.WorkflowHooks(
      openCreate: { [unowned self] invocation in
        record("github.open_create_pull_request_modal", invocation.authority)
      },
      submitCreate: { [unowned self] in mutation("github.create_pull_request", $0) },
      checkoutPreflight: { Self.cleanCheckout($0) },
      prepareClose: { Self.closeAuthorization($0) },
      prepareMerge: { Self.mergeAuthorization($0) },
      checkout: { [unowned self] in mutation("github.checkout_pull_request", $0) },
      close: { [unowned self] in mutation("github.close_pull_request", $0) },
      openMerge: { [unowned self] invocation in
        record("github.open_merge_pull_request_modal", invocation.authority)
      },
      merge: { [unowned self] in mutation("github.merge_pull_request", $0) })
  }

  private func record(
    _ actionID: ActionID, _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) -> GitActionResult {
    actionIDs.append(actionID)
    authorities.append(authority)
    return .succeeded
  }

  private func mutation(
    _ actionID: ActionID,
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    actionIDs.append(actionID)
    authorities.append(invocation.authority)
    mutationInvocations.append(invocation)
    return GitHubWorkflowCoordinator.WorkflowMutationResult(
      dispatchResult: .succeeded, outcome: mutationOutcome)
  }

  private static func cleanCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) -> GitHubCheckoutAuthorization? {
    guard let summary = invocation.authority.pullRequest,
      let localHeadObjectID = invocation.authority.localHeadObjectID,
      let presentation = try? GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: invocation.targetID,
        contextGeneration: invocation.authority.binding.contextGeneration)
    else { return nil }
    return GitHubCheckoutAuthorization(
      context: GitHubCheckoutLiveContext(
        presentation: presentation,
        localRepositoryID: invocation.authority.binding.localRepositoryID,
        localFullRef: invocation.authority.localFullRef,
        localHeadObjectID: localHeadObjectID,
        workingTreeDirty: invocation.authority.workingTreeDirty),
      confirmationID: nil)
  }

  private static func closeAuthorization(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? {
    guard let summary = invocation.authority.pullRequest,
      let presentation = try? GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: invocation.targetID,
        contextGeneration: invocation.authority.binding.contextGeneration)
    else { return nil }
    return GitHubWorkflowCoordinator.WorkflowCloseAuthorization(
      binding: GitHubCloseConfirmationBinding(presentation: presentation),
      confirmationID: GitHubConfirmationID())
  }

  private static func mergeAuthorization(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePreparationInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowMergeAuthorization? {
    guard let summary = invocation.authority.pullRequest,
      let presentation = try? GitHubPullRequestPresentationIdentity(
        summary: summary, acceptedTargetID: invocation.targetID,
        contextGeneration: invocation.authority.binding.contextGeneration),
      let authority = try? GitHubPullRequestMergeAuthority(
        repositoryID: summary.id.repositoryID, pullRequestNumber: summary.id.number,
        baseRefName: summary.baseRefName,
        mode: .ordinary(allowedMethods: [.mergeCommit], defaultMethod: .mergeCommit)),
      let authorization = try? GitHubMergeAuthorizationBinding(
        authority: authority, selectedMethod: .mergeCommit),
      let counts = try? GitHubCheckCounts(),
      let cleanup = try? GitHubMergeCleanupProgress(requested: [], completed: []),
      let binding = try? GitHubMergeConfirmationBinding(
        presentation: presentation, checks: GitHubCheckSummary(counts: counts),
        authorization: authorization, consequence: .immediate,
        cleanup: cleanup, cleanupBindings: nil)
    else { return nil }
    return GitHubWorkflowCoordinator.WorkflowMergeAuthorization(
      binding: binding, confirmationID: GitHubConfirmationID())
  }
}

@MainActor
final class GitHubConfirmationHookProbe {
  var checkoutAuthorization: GitHubCheckoutAuthorization?
  var closeAuthorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization?
  private(set) var presentations: [GitHubWorkflowCoordinator.WorkflowConfirmationInvocation] = []
  private(set) var mutationActionIDs: [ActionID] = []
  private(set) var mutationAuthorizations:
    [GitHubWorkflowCoordinator.WorkflowMutationAuthorization?] = []

  init(
    checkoutAuthorization: GitHubCheckoutAuthorization,
    closeAuthorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization
  ) {
    self.checkoutAuthorization = checkoutAuthorization
    self.closeAuthorization = closeAuthorization
  }

  var hooks: GitHubWorkflowCoordinator.WorkflowHooks {
    GitHubWorkflowCoordinator.WorkflowHooks(
      checkoutPreflight: { [unowned self] _ in checkoutAuthorization },
      prepareClose: { [unowned self] _ in closeAuthorization },
      presentConfirmation: { [unowned self] in presentations.append($0) },
      checkout: { [unowned self] invocation in
        mutation("github.checkout_pull_request", invocation)
      },
      close: { [unowned self] invocation in
        mutation("github.close_pull_request", invocation)
      })
  }

  private func mutation(
    _ actionID: ActionID,
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutationActionIDs.append(actionID)
    mutationAuthorizations.append(invocation.authorization)
    return GitHubWorkflowCoordinator.WorkflowMutationResult(
      dispatchResult: .succeeded, outcome: .applied)
  }
}

@MainActor
final class GitHubTerminationHookProbe {
  private var mutationStarts = 0
  private var mutationTask: Task<Void, Error>?
  private var presentationTerminations = 0

  var hooks: GitHubWorkflowCoordinator.WorkflowHooks {
    GitHubWorkflowCoordinator.WorkflowHooks(
      checkoutPreflight: { invocation in
        guard let summary = invocation.authority.pullRequest,
          let query = invocation.authority.currentQuery,
          let presentation = try? GitHubPullRequestPresentationIdentity(
            summary: summary, acceptedTargetID: invocation.targetID,
            contextGeneration: invocation.authority.binding.contextGeneration)
        else { return nil }
        return GitHubCheckoutAuthorization(
          context: GitHubCheckoutLiveContext(
            presentation: presentation,
            localRepositoryID: invocation.authority.binding.localRepositoryID,
            localFullRef: query.localFullRef,
            localHeadObjectID: query.localHeadObjectID,
            workingTreeDirty: false),
          confirmationID: nil)
      },
      checkout: { [unowned self] _ in
        mutationStarts += 1
        let task = Task { try await Task.sleep(for: .seconds(3_600)) }
        mutationTask = task
        do {
          try await task.value
        } catch {
          return GitHubWorkflowCoordinator.WorkflowMutationResult(
            dispatchResult: .unavailable(GitHubActionHandlers.unavailableRuntime()),
            outcome: .unresolved, diagnosticCode: "github_mutation_cancelled")
        }
        return GitHubWorkflowCoordinator.WorkflowMutationResult(
          dispatchResult: .succeeded, outcome: .applied)
      },
      cancelActiveMutations: { [unowned self] in
        mutationTask?.cancel()
      },
      terminatePresentations: { [unowned self] in
        presentationTerminations += 1
        return true
      })
  }

  func waitUntilMutationStarted() async {
    while mutationStarts == 0 { await Task.yield() }
  }

  func waitUntilPresentationsTerminated() async {
    while presentationTerminations == 0 { await Task.yield() }
  }

  func mutationStartCount() -> Int { mutationStarts }

  func terminationCount() -> Int { presentationTerminations }
}

@MainActor
final class GitHubDurableTerminationHookProbe {
  private let operationCoordinator: GitHubOperationCoordinator
  private let authorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization
  private let pullRequestID: GitHubPullRequestID
  private var process: Task<Void, Error>?
  private var persistence: Task<Void, Never>?
  private(set) var record: GitHubDurableUnresolvedMutation?
  private(set) var events: [String] = []

  init(
    operationCoordinator: GitHubOperationCoordinator,
    authorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization,
    pullRequestID: GitHubPullRequestID
  ) {
    self.operationCoordinator = operationCoordinator
    self.authorization = authorization
    self.pullRequestID = pullRequestID
  }

  var hooks: GitHubWorkflowCoordinator.WorkflowHooks {
    GitHubWorkflowCoordinator.WorkflowHooks(
      prepareClose: { [unowned self] _ in authorization },
      close: { [unowned self] invocation in
        guard
          let record = try? GitHubDurableUnresolvedMutation(
            operationID: invocation.operationID, kind: .close,
            target: .pullRequest(pullRequestID), intendedConsequence: .close),
          await operationCoordinator.begin(record) == .admitted
        else {
          return GitHubWorkflowCoordinator.WorkflowMutationResult(
            dispatchResult: .unavailable(GitHubActionHandlers.unavailableRuntime()),
            outcome: .notApplied)
        }
        self.record = record
        let process = Task { try await Task.sleep(for: .seconds(3_600)) }
        self.process = process
        events.append("process-started")
        _ = try? await process.value
        await persistence?.value
        events.append("process-cancelled")
        return GitHubWorkflowCoordinator.WorkflowMutationResult(
          dispatchResult: .unavailable(GitHubActionHandlers.unavailableRuntime()),
          outcome: .unresolved, diagnosticCode: "github_mutation_cancelled")
      },
      cancelActiveMutations: { [unowned self] in
        guard let record else { return }
        persistence = Task { @MainActor in
          try? await operationCoordinator.terminateStartedMutation(record)
          events.append("persisted")
          process?.cancel()
        }
      })
  }

  func waitUntilProcessStarted() async {
    while record == nil { await Task.yield() }
  }
}

actor GitHubReconciliationOrderProbe {
  private(set) var records: [GitHubDurableUnresolvedMutation] = []

  func record(_ value: GitHubDurableUnresolvedMutation) {
    records.append(value)
  }

  func snapshot() -> [GitHubDurableUnresolvedMutation] { records }
}

actor GitHubProductionReconciliationRunner: GitHubCommandRunning {
  enum Kind: Equatable {
    case pullRequestDetail
    case checks
    case repository
    case authentication
    case list
    case unexpected
  }

  private(set) var kinds: [Kind] = []
  private let failingKind: Kind?

  init(failingKind: Kind? = nil) {
    self.failingKind = failingKind
  }

  func run(_ request: GitHubCommandRequest) async -> GitHubCommandResult {
    let kind = Self.kind(request.arguments)
    kinds.append(kind)
    if kind == failingKind {
      return GitHubCommandResult(
        stdout: Data(), stderr: Data("injected failure".utf8), exitCode: 1)
    }
    let output: String
    switch kind {
    case .pullRequestDetail:
      output = """
        {"number":12,"title":"Pull request","state":"CLOSED","isDraft":false,
        "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
        "headRepository":{"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository"},
        "isCrossRepository":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",
        "url":"https://github.com/owner/repository/pull/12","updatedAt":"2026-08-01T00:00:00Z"}
        """
    case .checks, .list:
      output = "[]"
    case .repository:
      output = """
        {"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository",
        "defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,
        "squashMergeAllowed":true,"rebaseMergeAllowed":true,
        "viewerDefaultMergeMethod":"MERGE"}
        """
    case .authentication:
      output = "{\"hosts\":{\"github.com\":[{\"active\":true,\"state\":\"success\"}]}}"
    case .unexpected:
      return GitHubCommandResult(
        stdout: Data(), stderr: Data("unexpected".utf8), exitCode: 1)
    }
    return GitHubCommandResult(stdout: Data(output.utf8), stderr: Data(), exitCode: 0)
  }

  func snapshot() -> [Kind] { kinds }

  private static func kind(_ arguments: [String]) -> Kind {
    guard arguments.count >= 2 else { return .unexpected }
    switch (arguments[0], arguments[1]) {
    case ("pr", "view"): return .pullRequestDetail
    case ("pr", "checks"): return .checks
    case ("repo", "view"): return .repository
    case ("auth", "status"): return .authentication
    case ("pr", "list"): return .list
    default: return .unexpected
    }
  }
}

actor GitHubCheckoutQueueGate {
  private var paused = false
  private var isOpen = false
  private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
  private var openWaiters: [CheckedContinuation<Void, Never>] = []

  func pause() async {
    paused = true
    pauseWaiters.forEach { $0.resume() }
    pauseWaiters.removeAll()
    guard !isOpen else { return }
    await withCheckedContinuation { openWaiters.append($0) }
  }

  func waitUntilPaused() async {
    guard !paused else { return }
    await withCheckedContinuation { pauseWaiters.append($0) }
  }

  func open() {
    isOpen = true
    openWaiters.forEach { $0.resume() }
    openWaiters.removeAll()
  }
}

struct GitHubCheckoutObservationGitRunner: GitCommandRunning {
  let root: String
  let fullRef: String
  let objectID: GitObjectID
  var workingTreeDirty = false

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let output: String
    switch request.arguments {
    case ["rev-parse", "--show-toplevel"]: output = root
    case ["symbolic-ref", "--quiet", "HEAD"]: output = fullRef
    case ["rev-parse", "HEAD"]: output = objectID.rawValue
    case ["status", "--porcelain=v1", "-z"]:
      output = workingTreeDirty ? " M changed\0" : ""
    default:
      return .failed(exitCode: 1, stdout: Data(), stderr: Data("unexpected".utf8))
    }
    return .succeeded(stdout: Data(output.utf8), stderr: Data())
  }
}
