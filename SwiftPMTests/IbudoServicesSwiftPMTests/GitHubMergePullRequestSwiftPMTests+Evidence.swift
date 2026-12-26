import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubMergePullRequestSwiftPMTests additional evidence")
struct GitHubMergePullRequestSwiftPMTestsAdditional {
  @Test
  func queueRequiredExecutesWithoutStrategyAndBindsExactDeferredAuthority() async throws {
    let fixture = try GitHubMutationFixture()
    let entry = try GitHubMergeQueueEntry(id: "entry-7", status: .awaitingChecks)
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let binding = try fixture.queueBinding(authority: authority)
    #expect(binding.authorization.selectedMethod == nil)
    #expect(binding.consequence == .deferred)
    #expect(binding.authorization.authority == authority)
    let postAuthority = try fixture.queueAuthority(
      capability: .alreadyQueued,
      entry: GitHubMergeQueueEntry(id: entry.id, status: .queued))
    let result = await merge(
      fixture: fixture, binding: binding,
      postDetail: .detail(try fixture.detail(checkStatus: .pending)),
      authorities: [authority, postAuthority]
    ).result

    #expect(result.outcome == .applied)
    #expect(result.appliedKind == .scheduled)
    let request = await merge(
      fixture: fixture, binding: binding,
      postDetail: .detail(try fixture.detail(checkStatus: .pending)),
      authorities: [authority, postAuthority]
    ).runner.requests.last
    let payload = try #require(JSONSerialization.jsonObject(with: request!.body!) as? [String: Any])
    #expect((payload["query"] as? String)?.contains("enablePullRequestAutoMerge") == true)
    let variables = try #require(payload["variables"] as? [String: [String: String]])
    #expect(variables["input"]?["expectedHeadOid"] == fixture.headOID.rawValue)
  }

  @Test(arguments: ["method", "status", "capability"])
  func changedQueueAuthorityOrStatusRefusesBeforeCommand(_ drift: String) async throws {
    let fixture = try GitHubMutationFixture()
    let entry = try GitHubMergeQueueEntry(id: "entry-7", status: .awaitingChecks)
    let captured =
      drift == "status"
      ? try fixture.queueAuthority(capability: .alreadyQueued, entry: entry)
      : try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let live: GitHubPullRequestMergeAuthority
    switch drift {
    case "method":
      live = try fixture.queueAuthority(method: .rebase, capability: .canEnqueue, entry: nil)
    case "status":
      live = try fixture.queueAuthority(
        capability: .canEnqueue,
        entry: GitHubMergeQueueEntry(id: entry.id, status: .blocked))
    default:
      live = try fixture.queueAuthority(capability: .alreadyQueued, entry: entry)
    }
    let binding = try fixture.queueBinding(authority: captured)
    let runner = RecordingGitHubRunner([])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: try await coordinator(),
      readPresentation: { _ in binding.presentation },
      readDetail: { _ in try fixture.detail(checkStatus: .pending) },
      readAuthority: { _ in live })
    let token = await service.confirmMerge(binding)

    #expect(
      await service.merge(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: "queue-drift-\(drift)"
      ).failure == .stalePresentation)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func queuedOpenWithoutAuthoritativeEntryIsUnresolved() async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let binding = try fixture.queueBinding(authority: authority)
    let run = await merge(
      fixture: fixture, binding: binding,
      postDetail: .detail(try fixture.detail(checkStatus: .pending)),
      authorities: [authority, authority])
    #expect(run.result.outcome == .unresolved)
    #expect(run.result.appliedKind == nil)
  }

  @Test
  func matchingAutoMergeRequestWithoutQueueEntryIsScheduled() async throws {
    let fixture = try GitHubMutationFixture()
    let captured = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let scheduled = try fixture.queueAuthority(
      capability: .alreadyQueued, entry: nil,
      autoMergeRequest: GitHubAutoMergeRequest(method: .squash))
    let binding = try fixture.queueBinding(authority: captured)
    let run = await merge(
      fixture: fixture, binding: binding,
      postDetail: .detail(try fixture.detail(checkStatus: .pending)),
      authorities: [captured, scheduled])

    #expect(run.result.outcome == .applied)
    #expect(run.result.appliedKind == .scheduled)
  }

  @Test(arguments: ["repository", "ref", "oid"])
  func authoritativePostCommandHeadDriftIsNotAppliedAndSuppressesCleanup(
    _ drift: String
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let cleanup = GitHubCleanupRecorder()
    let postDetail = try fixture.detailWithHeadDrift(drift, state: .merged)
    let run = await merge(
      fixture: fixture, binding: binding, postDetail: .detail(postDetail),
      authorities: [binding.authorization.authority], cleanup: cleanup,
      initialCheckStatus: .passing, reply: .init(statusCode: 409))

    #expect(run.result.outcome == .notApplied)
    #expect(!run.result.terminationBlocked)
    #expect(await cleanup.records.isEmpty)
  }

  /// GitHub can still show the pull request as open just after it accepted the merge.
  @Test(arguments: [
    (GitHubHTTPResult(statusCode: 409), GitHubMutationOutcome.notApplied),
    (
      .success(
        #"{"data":{"mergePullRequest":null},"errors":[{"type":"UNPROCESSABLE","message":"No"}]}"#),
      .notApplied
    ),
    (.success(#"{"data":{"mergePullRequest":{"pullRequest":{"id":"PR_node"}}}}"#), .unresolved),
    (.success(#"{"data":{"mergePullRequest":null},"errors":[{"message":"Oops"}]}"#), .unresolved),
    (.init(statusCode: 408), .unresolved),
  ])
  func onlyARefusalProvesThatAnOpenPullRequestWasNotMerged(
    reply: GitHubHTTPResult, outcome: GitHubMutationOutcome
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBinding()
    let run = await merge(
      fixture: fixture, binding: binding, postDetail: .detail(try fixture.detail()),
      authorities: [binding.authorization.authority, binding.authorization.authority],
      initialCheckStatus: .noChecks, reply: reply)
    #expect(run.result.outcome == outcome)
    #expect(run.result.terminationBlocked == (outcome == .unresolved))
  }

  /// Being rate limited refuses the merge, and the read after it as well.
  @Test
  func aRefusedMergeIsNotAppliedEvenWhenGitHubCannotBeReadAfterwards() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBinding()
    let run = await merge(
      fixture: fixture, binding: binding, postDetail: .unavailable,
      authorities: [binding.authorization.authority], initialCheckStatus: .noChecks,
      reply: .init(body: Data(#"{"message":"Rate limited."}"#.utf8), statusCode: 429))
    #expect(run.result.outcome == .notApplied)
    #expect(run.result.refusal == "Rate limited.")
    #expect(!run.result.terminationBlocked)
  }

  @Test
  func authoritativePostCommandQueueMethodDriftIsNotApplied() async throws {
    let fixture = try GitHubMutationFixture()
    let captured = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let live = try fixture.queueAuthority(
      method: .rebase, capability: .alreadyQueued, entry: nil,
      autoMergeRequest: GitHubAutoMergeRequest(method: .rebase))
    let run = await merge(
      fixture: fixture, binding: try fixture.queueBinding(authority: captured),
      postDetail: .detail(try fixture.detail(checkStatus: .pending)),
      authorities: [captured, live], reply: .init(statusCode: 422))

    #expect(run.result.outcome == .notApplied)
    #expect(run.result.appliedKind == nil)
    #expect(!run.result.terminationBlocked)
  }

  @Test
  func sameRunCleanupReleasesSameRepositoryAfterCleanupStops() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let persistence = GitHubUnresolvedRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let gate = GitHubAsyncGate()
    let details = GitHubDetailSequence([
      try fixture.detail(), try fixture.detail(state: .merged),
    ])
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), .success()]),
      coordinator: coordinator,
      readPresentation: { _ in binding.presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { _ in binding.authorization.authority },
      runCleanup: { record in
        await gate.wait()
        let progress = try! GitHubMergeCleanupProgress(
          requested: record.cleanup!.requested, completed: [])
        return GitHubMergeCleanupReport(progress: progress, steps: [])
      })
    let token = await service.confirmMerge(binding)
    let merge = Task {
      await service.merge(
        binding, confirmationID: token, localRepositoryRoot: "/repo",
        operationID: "cleanup-suspended")
    }
    await gate.waitUntilEntered()

    let sameRepository = try fixture.closeRecord(operationID: "same-repository")
    let otherRepository = try fixture.closeRecord(
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/other"),
      operationID: "other-repository")
    #expect(await coordinator.begin(sameRepository) == .excluded)
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .refusedActiveMutation)
    #expect(await coordinator.begin(otherRepository) == .admitted)

    await gate.open()
    let result = await merge.value
    #expect(result.outcome == .applied)
    #expect(result.cleanup?.completed.isEmpty == true)
    #expect(!result.terminationBlocked)
    #expect(await persistence.records.isEmpty)
    #expect(await coordinator.begin(sameRepository) == .admitted)
  }

  @Test
  func queuedUnavailableDetailIsUnresolvedAndSuppressesCleanup() async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let binding = try fixture.queueBinding(authority: authority)
    let cleanup = GitHubCleanupRecorder()
    let run = await merge(
      fixture: fixture, binding: binding, postDetail: .unavailable,
      authorities: [authority], cleanup: cleanup)
    #expect(run.result.outcome == .unresolved)
    #expect(run.result.terminationBlocked)
    #expect(await cleanup.records.isEmpty)
  }

  @Test
  func queuedUnavailableAuthorityIsUnresolvedAndSuppressesCleanup() async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let binding = try fixture.queueBinding(authority: authority)
    let cleanup = GitHubCleanupRecorder()
    let presentation = binding.presentation
    let details = GitHubDetailOutcomeSequence([
      .detail(try fixture.detail(checkStatus: .pending)),
      .detail(try fixture.detail(checkStatus: .pending)),
    ])
    let authorities = GitHubAuthorityOutcomeSequence([.authority(authority), .unavailable])
    let runner = RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), .success()])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: try await coordinator(),
      readPresentation: { _ in presentation }, readDetail: { try await details.next($0) },
      readAuthority: { try await authorities.next($0) },
      runCleanup: { await cleanup.run($0) })
    let token = await service.confirmMerge(binding)
    let result = await service.merge(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: "queue-authority-unavailable")
    #expect(result.outcome == .unresolved)
    #expect(await cleanup.records.isEmpty)
  }

  @Test
  func unresolvedDeferredMergePersistsConfirmedQueueMethod() async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    let binding = try fixture.queueBinding(authority: authority)
    let details = GitHubDetailOutcomeSequence([
      .detail(try fixture.detail(checkStatus: .pending)),
      .detail(try fixture.detail(checkStatus: .pending)),
    ])
    let authorities = GitHubAuthorityOutcomeSequence([
      .authority(authority), .unavailable,
    ])
    let persistence = GitHubUnresolvedRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), .success()]),
      coordinator: coordinator,
      readPresentation: { _ in binding.presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { try await authorities.next($0) })
    let token = await service.confirmMerge(binding)

    let result = await service.merge(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: "persist-confirmed-method")

    #expect(result.outcome == .unresolved)
    #expect(
      await persistence.records.first?.intendedConsequence
        == .merge(.deferred(method: .squash)))
  }

  private func merge(
    fixture: GitHubMutationFixture, binding: GitHubMergeConfirmationBinding,
    postDetail: GitHubDetailOutcomeSequence.Outcome,
    authorities: [GitHubPullRequestMergeAuthority],
    cleanup: GitHubCleanupRecorder? = nil,
    initialCheckStatus: GitHubCheckOverallStatus = .pending,
    reply: GitHubHTTPResult = .success()
  ) async -> (result: GitHubPullRequestMutationResult, runner: RecordingGitHubRunner) {
    let details = GitHubDetailOutcomeSequence([
      .detail(try! fixture.detail(checkStatus: initialCheckStatus)), postDetail,
    ])
    let authoritySequence = GitHubAuthorityOutcomeSequence(authorities.map { .authority($0) })
    let runner = RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), reply])
    let runCleanup: GitHubPullRequestMutationService.RunCleanup?
    if let cleanup {
      runCleanup = { record in await cleanup.run(record) }
    } else {
      runCleanup = nil
    }
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: try! await coordinator(),
      readPresentation: { _ in binding.presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { try await authoritySequence.next($0) },
      runCleanup: runCleanup)
    let token = await service.confirmMerge(binding)
    let result = await service.merge(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: UUID().uuidString)
    return (result, runner)
  }

  private func coordinator() async throws -> GitHubOperationCoordinator {
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    return coordinator
  }
}

private actor GitHubAuthorityOutcomeSequence {
  enum Outcome: Sendable {
    case authority(GitHubPullRequestMergeAuthority)
    case unavailable
  }

  private var outcomes: [Outcome]
  init(_ outcomes: [Outcome]) { self.outcomes = outcomes }

  func next(_: GitHubPullRequestID) throws -> GitHubPullRequestMergeAuthority {
    guard !outcomes.isEmpty else { throw GitHubServiceError.mergeQueueAuthorityUnavailable }
    switch outcomes.removeFirst() {
    case .authority(let authority): return authority
    case .unavailable: throw GitHubServiceError.mergeQueueAuthorityUnavailable
    }
  }
}

extension GitHubMutationFixture {
  func queueAuthority(
    method: GitHubMergeMethod = .squash,
    capability: GitHubMergeQueueCapability,
    entry: GitHubMergeQueueEntry?,
    autoMergeRequest: GitHubAutoMergeRequest? = nil
  ) throws -> GitHubPullRequestMergeAuthority {
    try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 7, baseRefName: "main",
      mode: .queueRequired(
        method: method, capability: capability, entry: entry,
        autoMergeRequest: autoMergeRequest))
  }

  func queueBinding(authority: GitHubPullRequestMergeAuthority) throws
    -> GitHubMergeConfirmationBinding
  {
    try GitHubMergeConfirmationBinding(
      presentation: presentation(), checks: detail(checkStatus: .pending).checks,
      authorization: GitHubMergeAuthorizationBinding(
        authority: authority, selectedMethod: nil), consequence: .deferred,
      cleanup: GitHubMergeCleanupProgress(requested: [], completed: []),
      cleanupBindings: nil)
  }

  func mergeBindingWithCleanup() throws -> GitHubMergeConfirmationBinding {
    let progress = try GitHubMergeCleanupProgress(
      requested: [.deleteRemoteHead], completed: [])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: localOID),
      switchTarget: nil,
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: headRepository, fullRef: "refs/heads/feature",
        objectID: headOID))
    return try GitHubMergeConfirmationBinding(
      presentation: presentation(), checks: detail().checks,
      authorization: GitHubMergeAuthorizationBinding(
        authority: ordinaryAuthority(), selectedMethod: .squash),
      consequence: .immediate, cleanup: progress, cleanupBindings: bindings)
  }

  func detailWithHeadDrift(
    _ drift: String, state: GitHubPullRequestState
  ) throws -> GitHubPullRequestDetail {
    let original = try summary(state: state)
    let otherRepository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "other/widgets")
    let otherOID = try GitObjectID(String(repeating: "9", count: 40))
    let summary = try GitHubPullRequestSummary(
      id: original.id, title: original.title, state: original.state,
      isDraft: original.isDraft, baseRefName: original.baseRefName,
      headRefName: drift == "ref" ? "other-feature" : original.headRefName,
      headObjectID: drift == "oid" ? otherOID : original.headObjectID,
      headRepositoryID: drift == "repository" ? otherRepository : original.headRepositoryID,
      crossRepository: original.crossRepository, mergeability: original.mergeability,
      url: original.url, updatedAt: original.updatedAt)
    return GitHubPullRequestDetail(
      summary: summary, checks: GitHubCheckSummary(counts: try GitHubCheckCounts()))
  }

  func closeRecord(
    repository: GitHubRepositoryID? = nil, operationID: String
  ) throws -> GitHubDurableUnresolvedMutation {
    let repository = repository ?? self.repository
    return try GitHubDurableUnresolvedMutation(
      operationID: operationID, kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close)
  }
}
