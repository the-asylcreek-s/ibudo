import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

enum GitHubRuntimeTestError: Error { case unexpectedRead }

struct NoOpGitHubTestEnvironment: RepositoryEnvironmentResolving {
  var values: [String: String] = [:]
  func resolve(root: String) async throws -> [String: String] { values }
}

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
  private(set) var error: GitHubServiceError?

  /// The repository that the checkout's remote names now.
  private(set) var movedTo: GitHubRepositoryID?

  func failing(_ error: GitHubServiceError?) { self.error = error }

  func moving(to repositoryID: GitHubRepositoryID) { movedTo = repositoryID }

  private var duringRead: (@MainActor @Sendable () async -> Void)?

  func duringRead(_ look: @escaping @MainActor @Sendable () async -> Void) { duringRead = look }

  func record() async {
    count += 1
    await duringRead?()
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
  private var reads = 0
  private var holdingNextRead = false
  private var heldRead: CheckedContinuation<Void, Never>?
  private var didHold = false

  func holdNextRead() { holdingNextRead = true }

  func waitForHeldRead(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("held current-branch read", file: file, line: line) { didHold }
  }

  func releaseHeldRead() {
    heldRead?.resume()
    heldRead = nil
  }

  func record(_ query: GitHubCurrentBranchQueryIdentity) {
    captured = query
  }

  func query() -> GitHubCurrentBranchQueryIdentity? {
    captured
  }

  func read(_ query: GitHubCurrentBranchQueryIdentity) async -> GitHubPullRequestSummary? {
    captured = query
    reads += 1
    if holdingNextRead {
      holdingNextRead = false
      didHold = true
      await withCheckedContinuation { heldRead = $0 }
    }
    return result
  }

  func setResult(_ result: GitHubPullRequestSummary?) {
    self.result = result
  }

  func readCount() -> Int {
    reads
  }
}

actor GitHubListQueryProbe {
  private var captured: GitHubPullRequestListQuery?
  private var result: [GitHubPullRequestSummary]
  private let suspends: Bool
  private var reads = 0
  private var cancelled = false
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var error: GitHubServiceError?

  init(result: [GitHubPullRequestSummary], suspends: Bool = false) {
    self.result = result
    self.suspends = suspends
  }

  func returning(_ result: [GitHubPullRequestSummary]) { self.result = result }

  func failing(_ error: GitHubServiceError?) { self.error = error }

  func read(_ query: GitHubPullRequestListQuery) async -> [GitHubPullRequestSummary] {
    captured = query
    reads += 1
    if suspends {
      await withTaskCancellationHandler {
        await withCheckedContinuation { releaseWaiters.append($0) }
      } onCancel: {
        Task { await self.recordCancellation() }
      }
    }
    return result
  }

  func query() -> GitHubPullRequestListQuery? {
    captured
  }

  func waitUntilStarted(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("list read to start", file: file, line: line) { reads > 0 }
  }

  func waitUntilRead(
    _ repositoryID: GitHubRepositoryID, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("list read of \(repositoryID)", file: file, line: line) {
      captured?.repositoryID == repositoryID
    }
  }

  func readCount() -> Int {
    reads
  }

  func waitUntilCancelled(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("list read to be cancelled", file: file, line: line) { cancelled }
  }

  func wasCancelled() -> Bool { cancelled }

  func release() {
    for waiter in releaseWaiters { waiter.resume() }
    releaseWaiters.removeAll()
  }

  private func recordCancellation() { cancelled = true }
}

actor GitHubCheckReadProbe {
  private var ids: [GitHubPullRequestID] = []
  private var head: GitObjectID
  private var counts: GitHubCheckCounts
  private var duringRead: (@MainActor @Sendable () -> Void)?

  init(
    head: GitObjectID = try! GitObjectID(String(repeating: "a", count: 40)),
    counts: GitHubCheckCounts = try! GitHubCheckCounts(pass: 1)
  ) {
    self.head = head
    self.counts = counts
  }

  func returning(head: GitObjectID) { self.head = head }

  func duringRead(_ look: @escaping @MainActor @Sendable () -> Void) { duringRead = look }

  nonisolated static func reader(
    _ probe: GitHubCheckReadProbe?
  ) -> (@Sendable (GitHubPullRequestID) async throws -> GitHubCheckSummary)? {
    guard let probe else { return nil }
    return { id in try await probe.read(id) }
  }

  func read(_ id: GitHubPullRequestID) async throws -> GitHubCheckSummary {
    ids.append(id)
    await duringRead?()
    return GitHubCheckSummary(counts: counts, headObjectID: head)
  }

  func snapshot() -> [GitHubPullRequestID] { ids }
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

  func waitUntilStarted(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("cancellable read to start", file: file, line: line) { started }
  }

  func waitUntilCancelled(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("cancellable read to be cancelled", file: file, line: line) {
      cancelled
    }
  }

  private func recordCancellation() {
    cancelled = true
  }
}

actor GitHubAsyncCompletionProbe {
  private var completed = false

  func recordCompletion() { completed = true }
  func isCompleted() -> Bool { completed }
}

actor GitHubCancellationReturningHeadReadProbe {
  private var armed = false
  private var started = false
  private var cancelled = false
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  private var failure: (any Error)?

  func arm() { armed = true }
  func fail(_ error: any Error) { failure = error }

  func read(
    repositoryID: GitHubRepositoryID, upstream: GitHubPublishedUpstream
  ) async throws -> GitHubHeadRefIdentity {
    if let failure { throw failure }
    guard armed else { return try identity(repositoryID: repositoryID, upstream: upstream) }
    started = true
    await withTaskCancellationHandler {
      await withCheckedContinuation { releaseContinuation = $0 }
    } onCancel: {
      Task { await self.recordCancellation() }
    }
    return try identity(repositoryID: repositoryID, upstream: upstream)
  }

  func waitUntilStarted(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("head read to start", file: file, line: line) { started }
  }

  func waitUntilCancelled(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("head read to be cancelled", file: file, line: line) { cancelled }
  }

  func wasCancelled() -> Bool { cancelled }

  func release() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }

  private func recordCancellation() { cancelled = true }

  private func identity(
    repositoryID: GitHubRepositoryID, upstream: GitHubPublishedUpstream
  ) throws -> GitHubHeadRefIdentity {
    try GitHubHeadRefIdentity(
      repositoryID: repositoryID, fullRef: upstream.headFullRef,
      objectID: upstream.remoteTrackingObjectID)
  }
}

@MainActor
final class GitHubTerminationPresentationGate: GitHubWorkflowExecutorTestDouble {
  private var entered = false
  private var continuation: CheckedContinuation<Void, Never>?

  override func terminatePresentations() async -> Bool {
    entered = true
    await withCheckedContinuation { continuation = $0 }
    return true
  }

  func waitUntilEntered(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("termination presentation gate", file: file, line: line) { entered }
  }

  func open() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
class GitHubWorkflowExecutorTestDouble: GitHubWorkflowExecuting {
  func openCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation
  ) -> GitActionResult {
    .unavailable(GitHubActionHandlers.unavailableRuntime())
  }

  func resolveCreateSubmission(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreateSubmissionInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection? { nil }

  func invalidateCreateSubmission(_ formID: String) {}

  func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult { unavailableMutation() }

  func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization? { nil }

  func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? { nil }

  func prepareMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePreparationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMergeAuthorization? { nil }

  func presentConfirmation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowConfirmationInvocation
  ) {}

  func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult { unavailableMutation() }

  func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult { unavailableMutation() }

  func openMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation
  ) -> GitActionResult {
    .unavailable(GitHubActionHandlers.unavailableRuntime())
  }

  func merge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult { unavailableMutation() }

  func cancelActiveMutations() {}
  func terminatePresentations() async -> Bool { true }

  private func unavailableMutation() -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    GitHubWorkflowCoordinator.WorkflowMutationResult(
      dispatchResult: .unavailable(GitHubActionHandlers.unavailableRuntime()),
      outcome: .notApplied, diagnosticCode: "missing_github_test_executor")
  }
}

@MainActor
func boundGitHubExecutorReference(
  _ executor: any GitHubWorkflowExecuting = GitHubWorkflowExecutorTestDouble()
) throws -> GitHubWorkflowExecutorReference {
  let reference = GitHubWorkflowExecutorReference()
  try reference.bind(executor)
  return reference
}

@MainActor
class GitHubWorkflowHookProbe: GitHubWorkflowExecutorTestDouble {
  private(set) var actionIDs: [ActionID] = []
  private(set) var authorities: [GitHubWorkflowCoordinator.WorkflowAuthority] = []
  private(set) var createInvocations: [GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation] = []
  private(set) var mutationInvocations: [GitHubWorkflowCoordinator.WorkflowMutationInvocation] = []
  private let mutationOutcome: GitHubMutationOutcome

  init(mutationOutcome: GitHubMutationOutcome = .applied) {
    self.mutationOutcome = mutationOutcome
  }

  override func openCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation
  ) -> GitActionResult {
    actionIDs.append("github.open_create_pull_request_modal")
    createInvocations.append(invocation)
    return .succeeded
  }

  override func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.create_pull_request", invocation)
  }

  override func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization? { Self.cleanCheckout(invocation) }

  override func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? {
    Self.closeAuthorization(invocation)
  }

  override func prepareMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePreparationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMergeAuthorization? {
    Self.mergeAuthorization(invocation)
  }

  override func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.checkout_pull_request", invocation)
  }

  override func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.close_pull_request", invocation)
  }

  override func openMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation
  ) -> GitActionResult {
    record("github.open_merge_pull_request_modal", invocation.authority)
  }

  override func merge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.merge_pull_request", invocation)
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
final class GitHubCreateSelectionProbe: GitHubWorkflowHookProbe {
  private let selections: [GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection]
  private var selectionIndex = 0
  private(set) var submittedAuthorities: [GitHubWorkflowCoordinator.WorkflowAuthority] = []
  private(set) var submitCount = 0
  private(set) var invalidatedForms: [String] = []

  init(selections: [GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection]) {
    self.selections = selections
  }

  override func resolveCreateSubmission(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreateSubmissionInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection? {
    let selection = selections[min(selectionIndex, selections.count - 1)]
    selectionIndex += 1
    return selection
  }

  override func invalidateCreateSubmission(_ formID: String) {
    invalidatedForms.append(formID)
  }

  override func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    submitCount += 1
    submittedAuthorities.append(invocation.authority)
    return GitHubWorkflowCoordinator.WorkflowMutationResult(
      dispatchResult: .succeeded, outcome: .applied)
  }
}

@MainActor
final class GitHubConfirmationHookProbe: GitHubWorkflowExecutorTestDouble {
  var checkoutAuthorization: GitHubCheckoutAuthorization?
  var closeAuthorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization?
  private(set) var presentations: [GitHubWorkflowCoordinator.WorkflowConfirmationInvocation] = []
  private(set) var mutationActionIDs: [ActionID] = []
  private(set) var mutationAuthorizations:
    [GitHubWorkflowCoordinator.WorkflowMutationAuthorization?] = []

  init(
    checkoutAuthorization: GitHubCheckoutAuthorization? = nil,
    closeAuthorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization? = nil
  ) {
    self.checkoutAuthorization = checkoutAuthorization
    self.closeAuthorization = closeAuthorization
  }

  override func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization? { checkoutAuthorization }

  override func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? { closeAuthorization }

  override func presentConfirmation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowConfirmationInvocation
  ) {
    presentations.append(invocation)
  }

  override func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.checkout_pull_request", invocation)
  }

  override func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    mutation("github.close_pull_request", invocation)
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
final class GitHubTerminationHookProbe: GitHubWorkflowExecutorTestDouble {
  private var mutationStarts = 0
  private var mutationTask: Task<Void, Error>?
  private var presentationTerminations = 0

  override func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization? {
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
  }

  override func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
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
  }

  override func cancelActiveMutations() {
    mutationTask?.cancel()
  }

  override func terminatePresentations() async -> Bool {
    presentationTerminations += 1
    return true
  }

  func mutationStartCount() -> Int { mutationStarts }

  func terminationCount() -> Int { presentationTerminations }
}

@MainActor
final class GitHubDurableTerminationHookProbe: GitHubWorkflowExecutorTestDouble {
  private var operationCoordinator: GitHubOperationCoordinator?
  private var authorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization?
  private var pullRequestID: GitHubPullRequestID?
  private var process: Task<Void, Error>?
  private var persistence: Task<Void, Never>?
  private(set) var record: GitHubDurableUnresolvedMutation?
  private(set) var events: [String] = []

  func configure(
    operationCoordinator: GitHubOperationCoordinator,
    authorization: GitHubWorkflowCoordinator.WorkflowCloseAuthorization,
    pullRequestID: GitHubPullRequestID
  ) {
    self.operationCoordinator = operationCoordinator
    self.authorization = authorization
    self.pullRequestID = pullRequestID
  }

  override func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? { authorization }

  override func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    guard let operationCoordinator, let pullRequestID,
      let record = try? GitHubDurableUnresolvedMutation(
        operationID: invocation.operationID, kind: .close,
        target: .pullRequest(pullRequestID), intendedConsequence: .close,
        localRepositoryRoot: invocation.authority.binding.localRepositoryID.root),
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
  }

  override func cancelActiveMutations() {
    guard let record, let operationCoordinator else { return }
    persistence = Task { @MainActor in
      try? await operationCoordinator.terminateStartedMutation(record)
      events.append("persisted")
      process?.cancel()
    }
  }

  func waitUntilProcessStarted(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("mutation process to start", file: file, line: line) {
      record != nil
    }
  }
}

actor GitHubReconciliationOrderProbe {
  private(set) var records: [GitHubDurableUnresolvedMutation] = []

  func record(_ value: GitHubDurableUnresolvedMutation) {
    records.append(value)
  }

  func snapshot() -> [GitHubDurableUnresolvedMutation] { records }
}

actor GitHubProductionReconciliationRunner: GitHubHTTPExecuting {
  enum Kind: Equatable {
    case pullRequestDetail
    case checks
    case repository
    case list
    case head
    case unexpected
  }

  private(set) var kinds: [Kind] = []
  private let failingKind: Kind?

  init(failingKind: Kind? = nil) {
    self.failingKind = failingKind
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    let kind = Self.kind(request)
    kinds.append(kind)
    if kind == failingKind {
      return GitHubHTTPResult(statusCode: 403)
    }
    let output: String
    switch kind {
    case .pullRequestDetail:
      output = """
        {"number":12,"title":"Pull request","state":"CLOSED","isDraft":false,
        "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
        "headRepository":{"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository"},
        "isCrossRepository":false,"mergeable":"MERGEABLE",
        "url":"https://github.com/owner/repository/pull/12","updatedAt":"2026-08-01T00:00:00Z"}
        """
    case .checks:
      output = GitHubHTTPTestPayload.emptyChecks
    case .list:
      output = "{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[]}}}}"
    case .repository:
      output = """
        {"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository",
        "defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,
        "squashMergeAllowed":true,"rebaseMergeAllowed":true,
        "viewerDefaultMergeMethod":"MERGE"}
        """
    case .head:
      output = "{\"data\":{\"repository\":{\"owner\":{\"__typename\":\"User\",\"login\":\"owner\"},\"ref\":null}}}"
    case .unexpected:
      return GitHubHTTPResult(statusCode: 500)
    }
    return GitHubHTTPResult(
      body: Data(GitHubHTTPTestPayload.wrap(output, kind: kind).utf8), statusCode: 200)
  }

  func snapshot() -> [Kind] { kinds }

  private static func kind(_ request: GitHubHTTPRequest) -> Kind {
    let query = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
    if query.contains("statusCheckRollup") { return .checks }
    if query.contains("pullRequests(first:30") { return .list }
    if query.contains("defaultBranchRef") { return .repository }
    if query.contains("pullRequest(number:") { return .pullRequestDetail }
    if query.contains("qualifiedName") { return .head }
    return .unexpected
  }
}

actor GitHubCheckoutQueueGate {
  private var paused = false
  private var isOpen = false
  private var openWaiters: [CheckedContinuation<Void, Never>] = []

  func pause() async {
    paused = true
    guard !isOpen else { return }
    await withCheckedContinuation { openWaiters.append($0) }
  }

  func waitUntilPaused(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("checkout queue to pause", file: file, line: line) { paused }
  }

  func open() {
    isOpen = true
    for waiter in openWaiters { waiter.resume() }
    openWaiters.removeAll()
  }
}

struct GitHubCheckoutObservationGitRunner: GitCommandRunning {
  let root: String
  let fullRef: String
  let objectID: GitObjectID
  var workingTreeDirty = false
  var onFetch: (@Sendable () async -> GitCommandResult)?

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.first == "fetch", let onFetch { return await onFetch() }
    let output: String
    switch request.arguments {
    case ["remote"]: output = "origin"
    case ["remote", "get-url", "--", "origin"]: output = "git@github.com:owner/repository.git"
    case ["ls-remote", "--get-url", "--", "origin"]: output = "git@github.com:owner/repository.git"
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

enum GitHubHTTPTestPayload {
  private static let templateLock = NSLock()
  nonisolated(unsafe) private static var templateRepositoryURL: URL?

  static func prepareRepository(at directory: URL) throws {
    let template = try cachedTemplateRepository()
    let fm = FileManager.default
    if fm.fileExists(atPath: directory.path) {
      try fm.removeItem(at: directory)
    }
    try fm.copyItem(at: template, to: directory)
  }

  private static func cachedTemplateRepository() throws -> URL {
    templateLock.lock()
    defer { templateLock.unlock() }
    if let existing = templateRepositoryURL, FileManager.default.fileExists(atPath: existing.path) {
      return existing
    }
    let template = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-github-repo-template-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    for arguments in [
      ["-c", "init.defaultBranch=main", "init", "--quiet", template.path],
      ["-C", template.path, "remote", "add", "origin", "https://github.com/owner/repository.git"],
    ] {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { throw NSError(domain: "GitHubFixture", code: 1) }
    }
    templateRepositoryURL = template
    return template
  }
  static let emptyChecks =
    "{\"data\":{\"repository\":{\"pullRequest\":{\"headRefOid\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"mergeStateStatus\":\"CLEAN\",\"statusCheckRollup\":null}}}}"
  static func wrap(_ json: String, kind: GitHubProductionReconciliationRunner.Kind) -> String {
    switch kind {
    case .repository: return "{\"data\":{\"viewer\":{\"login\":\"viewer\"},\"repository\":\(json)}}"
    case .pullRequestDetail: return "{\"data\":{\"repository\":{\"pullRequest\":\(json)}}}"
    default: return json
    }
  }
}
