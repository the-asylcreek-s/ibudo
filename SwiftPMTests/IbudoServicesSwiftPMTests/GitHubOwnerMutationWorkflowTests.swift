import IbudoCore
import Testing

@testable import IbudoServices

struct GitHubOwnerMutationWorkflowTests {
  @Test(arguments: [false, true])
  func beginReleasesTheCallerLeaseAndAllowsLaterGitCommands(replay: Bool) async throws {
    let transport = GitHubOwnerStub(dropBegin: replay, loseFirstReceipt: replay)
    let owner = try await makeGitHubOwnerService(transport)
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: emptyCoordinator(), reconcile: { _ in })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let checkout = GitRepositoryID(root: "/repo")
    let intent = ownerCloseIntent(number: 7)
    if replay {
      await #expect(throws: ServerGitHubService.Failure.self) {
        _ = try await workflow.submit(
          intent, repository: repository, checkout: checkout, operationID: "original")
      }
    }

    let gitTransport = GitServerStub(root: checkout.root, serverID: "owner")
    let git = ServerGitService(client: ServerServiceClient(transport: gitTransport))
    let binding = try await git.binding(for: checkout)
    let backend = GitHubRemoteBackend(server: git, binding: binding, forwardedGitHub: owner)
    let runner = GitHubRoutingGitRunner()
    let readStatus: @Sendable () async -> Bool = {
      let result = await runner.run(.init(
        repoRoot: checkout.root, repositoryID: checkout, arguments: ["status"], timeout: 10,
        requestID: GitRequestID("status")))
      return result.succeeded
    }
    await transport.inspectBegin { operationID in
      #expect(operationID == (replay ? "original" : "submit"))
      let counts = await gitTransport.counts()
      #expect(counts.acquires == 1)
      #expect(counts.releases == 1)
    }
    try await GitHubEnvironmentScope.withRepository(checkout, backend: backend) {
      if replay { try #require(await readStatus()) }
      let receipt = try await workflow.submit(
        intent, repository: repository, checkout: checkout, operationID: "submit",
        validate: {
          #expect(!replay)
          return await readStatus()
        })
      #expect(receipt.result?.outcome == .applied)
      try #require(await readStatus())
      #expect(await gitTransport.counts().acquires == 2)
    }
    #expect(await gitTransport.counts().releases == 2)
  }

  @Test
  func recoverReleasesTheCallerLeaseAndAllowsLaterGitCommands() async throws {
    let transport = GitHubOwnerStub()
    let owner = try await makeGitHubOwnerService(transport)
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: emptyCoordinator(), reconcile: { _ in })
    let checkout = GitRepositoryID(root: "/repo")
    let gitTransport = GitServerStub(root: checkout.root, serverID: "owner")
    let git = ServerGitService(client: ServerServiceClient(transport: gitTransport))
    let binding = try await git.binding(for: checkout)
    let backend = GitHubRemoteBackend(server: git, binding: binding, forwardedGitHub: owner)
    let runner = GitHubRoutingGitRunner()
    let status = GitCommandRequest(
      repoRoot: checkout.root, repositoryID: checkout, arguments: ["status"], timeout: 10,
      requestID: GitRequestID("status"))

    await transport.inspectRecover { operationID in
      #expect(operationID == "recover")
      let counts = await gitTransport.counts()
      #expect(counts.acquires == 1)
      #expect(counts.releases == 1)
    }
    try await GitHubEnvironmentScope.withRepository(checkout, backend: backend) {
      try #require(await runner.run(status).succeeded)
      let receipt = try await workflow.recover("recover", checkout: checkout)
      #expect(receipt.result?.outcome == .applied)
      try #require(await runner.run(status).succeeded)
      #expect(await gitTransport.counts().acquires == 2)
    }
    #expect(await gitTransport.counts().releases == 2)
    #expect(await transport.operations == ["github.mutation.recover:recover"])
  }

  @Test
  func ambiguousSubmissionKeepsItsOwnerAndIDAcrossDifferentAttempts() async throws {
    let transport = GitHubOwnerStub(loseFirstReceipt: true)
    let owner = try await makeGitHubOwnerService(transport)
    let replacementTransport = GitHubOwnerStub(dropBegin: false)
    let replacement = try await makeGitHubOwnerService(replacementTransport)
    let connections = OwnerConnectionSequence([owner, replacement])
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in await connections.next() }, coordinator: emptyCoordinator(),
      reconcile: { _ in })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let checkout = GitRepositoryID(root: "/repo")
    let first = ownerCloseIntent(number: 7)
    await #expect(
      throws: ServerGitHubService.Failure.unconfirmed(
        owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: "original"
      )
    ) {
      _ = try await workflow.submit(
        first, repository: repository, checkout: checkout, operationID: "original")
    }
    await #expect(throws: GitHubOwnerMutationWorkflow.Failure.pendingReceipt) {
      _ = try await workflow.submit(
        ownerCloseIntent(number: 8), repository: repository, checkout: checkout,
        operationID: "different")
    }
    let receipt = try await workflow.submit(
      first, repository: repository, checkout: checkout, operationID: "retry",
      validate: {
        Issue.record("Receipt retry revalidated the original effect")
        return false
      })
    #expect(receipt.operationID == "original")
    #expect(receipt.result?.outcome == .applied)
    #expect(
      await transport.operations == [
        "github.mutation.begin:original", "github.mutation.complete:original",
        "github.mutation.complete:original", "github.mutation.begin:original",
      ])
    #expect(await replacementTransport.operations.isEmpty)
  }

  @Test(arguments: [0, 1])
  func ownerCanClearAnUnadmittedAttemptAfterReceiptTransportFailures(_ failures: Int) async throws {
    let transport = GitHubOwnerStub(
      loseFirstReceipt: true, unknownOperationAfterReceiptFailures: failures + 1)
    let owner = try await makeGitHubOwnerService(transport)
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: emptyCoordinator(), reconcile: { _ in })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let checkout = GitRepositoryID(root: "/repo")
    await #expect(throws: ServerGitHubService.Failure.self) {
      _ = try await workflow.submit(
        ownerCloseIntent(number: 7), repository: repository, checkout: checkout, operationID: "lost"
      )
    }
    let different = ownerCloseIntent(number: 7, headRepository: "fork/repo")
    for _ in 0..<failures {
      await #expect(throws: GitHubOwnerMutationWorkflow.Failure.pendingReceipt) {
        _ = try await workflow.submit(
          different, repository: repository, checkout: checkout, operationID: "new")
      }
      #expect(await workflow.hasPending(repository, checkout: checkout))
    }
    let receipt = try await workflow.submit(
      different, repository: repository, checkout: checkout, operationID: "new")
    #expect(receipt.operationID == "new")
    #expect(await workflow.hasPending(repository, checkout: checkout) == false)
    let lookups = Array(repeating: "github.mutation.complete:lost", count: failures + 2)
    #expect(
      await transport.operations == ["github.mutation.begin:lost"] + lookups + [
        "github.mutation.begin:new"
      ])
  }

  @Test
  func legacyRowBlocksReplayOfTheExactPendingIntent() async throws {
    let transport = GitHubOwnerStub(loseFirstReceipt: true)
    let owner = try await makeGitHubOwnerService(transport)
    let store = emptyCoordinator()
    let recovery = LegacyRecoveryFixture()
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: store,
      reconcile: { record in
        guard await store.beginReconciliation(record) else { return }
        try? await store.completeReconciliation(record, outcome: recovery.next())
      })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let checkout = GitRepositoryID(root: "/repo")
    let intent = ownerCloseIntent(number: 7)
    await #expect(throws: ServerGitHubService.Failure.self) {
      _ = try await workflow.submit(
        intent, repository: repository, checkout: checkout, operationID: "lost")
    }
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "legacy", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close, workingRepositoryID: checkout)
    #expect(await store.begin(record) == .admitted)
    try await store.markUnresolved(record)
    await #expect(throws: GitHubOwnerMutationWorkflow.Failure.legacyExcluded) {
      _ = try await workflow.submit(
        intent, repository: repository, checkout: checkout, operationID: "retry")
    }
    #expect(
      await transport.operations == ["github.mutation.begin:lost", "github.mutation.complete:lost"])
    let receipt = try await workflow.submit(
      intent, repository: repository, checkout: checkout, operationID: "retry")
    #expect(receipt.operationID == "lost")
    #expect(await store.syncDisposition(for: repository) == .ordinary)
  }

  @Test
  func quittingCancelsTheLocalWaitForAVerifiedDurableAdmission() async throws {
    let transport = GitHubOwnerStub(dropBegin: false, runningBegin: true)
    let owner = try await makeGitHubOwnerService(transport)
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: emptyCoordinator(), reconcile: { _ in })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let checkout = GitRepositoryID(root: "/repo")
    let submission = Task {
      try await workflow.submit(
        ownerCloseIntent(number: 7), repository: repository, checkout: checkout, operationID: "quit"
      )
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while await !workflow.isAdmitted("quit"), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await workflow.isAdmitted("quit"))
    await workflow.cancelWaits()
    let lastStatus = try await submission.value
    #expect(lastStatus.running)
    #expect(lastStatus.result == nil)
    #expect(await transport.operations == ["github.mutation.begin:quit"])
  }

  @Test
  func localCloseAdmitsADeletedHeadRepository() async throws {
    let fixture = try GitHubMutationFixture()
    let live = try fixture.summary()
    let summary = try GitHubPullRequestSummary(
      id: live.id, title: live.title, state: .open, isDraft: false,
      baseRefName: live.baseRefName, headRefName: live.headRefName,
      headObjectID: live.headObjectID, headRepositoryID: nil, crossRepository: .yes,
      mergeability: live.mergeability, url: live.url,
      updatedAt: live.updatedAt)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: "deleted", contextGeneration: 4)
    let reads = OwnerSummaryReads()
    let transport = GitHubOwnerStub(dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in
        Issue.record("Owner admission should read the PR summary once")
        return presentation
      },
      readDetail: { _ in
        Issue.record("Closing should not read check pages")
        throw GitHubServiceError.malformedOutput
      },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }),
      readSummary: { id in
        await reads.record(id)
        return summary
      })
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let confirmation = await service.confirmClose(binding)
    let result = await service.close(
      binding, confirmationID: confirmation, localRepositoryRoot: "/repo",
      operationID: "deleted-head")
    #expect(result.outcome == .applied)
    #expect(await reads.ids == [summary.id])
    #expect(await transport.operations == ["github.mutation.begin:deleted-head"])
    #expect(await runner.requests.isEmpty)
  }

  @Test(arguments: [(true, nil), (true, "stale_context"), (false, nil)] as [(Bool, String?)])
  func localCloseRequiresConfirmationAndNeverFallsBackToRawWrites(
    journal: Bool, refusal: String?
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let transport = GitHubOwnerStub(journal: journal, dropBegin: false, refusal: refusal)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let binding = try GitHubCloseConfirmationBinding(presentation: fixture.presentation())
    let detail = try fixture.detail()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in binding.presentation },
      readDetail: { _ in detail },
      readAuthority: { _ in throw GitHubServiceError.mergeQueueAuthorityUnavailable },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let token = await service.confirmClose(binding)
    let rejected = await service.close(
      binding, confirmationID: GitHubConfirmationID(), localRepositoryRoot: "/repo",
      operationID: "unconfirmed")
    #expect(rejected.failure != nil)
    #expect(await transport.operations.isEmpty)
    let result = await service.close(
      binding, confirmationID: token, localRepositoryRoot: "/repo", operationID: "close")
    if journal {
      #expect(result.outcome == (refusal == nil ? .applied : .notApplied))
      #expect((result.serverRefusal != nil) == (refusal != nil))
      #expect(await transport.operations == ["github.mutation.begin:close"])
    } else {
      #expect(result.failure == .ownerUpgradeRequired)
      #expect(await transport.operations.isEmpty)
    }
    #expect(await runner.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  func localMergeMapsOwnerCleanupWithoutRunningSwiftCleanup(pendingCleanup: Bool) async throws {
    let fixture = try GitHubMutationFixture()
    let transport = GitHubOwnerStub(dropBegin: false, pendingMergeCleanup: pendingCleanup)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let detail = try fixture.detail()
    let reads = OwnerSummaryReads()
    let refreshes = OwnerSummaryReads()
    let (reports, report) = AsyncStream<GitHubPullRequestMutationResult>.makeStream()
    let onCleanup: (@Sendable (GitHubPullRequestMutationResult) async -> Void)?
    if pendingCleanup {
      onCleanup = { result in
        report.yield(result)
        report.finish()
      }
    } else {
      onCleanup = nil
    }
    let authority = try fixture.ordinaryAuthority()
    let checkout = GitRepositoryID(root: "/repo")
    let cleanup = try GitHubMergeCleanupProgress(requested: [.deleteRemoteHead], completed: [])
    let binding = try GitHubMergeConfirmationBinding(
      presentation: fixture.presentation(), checks: detail.checks,
      authorization: .init(authority: authority, selectedMethod: .squash),
      consequence: .immediate, cleanup: cleanup,
      cleanupBindings: .init(
        progress: cleanup, localRepositoryID: checkout, localHead: nil, switchTarget: nil,
        remoteHead: .init(
          repositoryID: fixture.headRepository,
          fullRef: "refs/heads/feature", objectID: fixture.headOID)))
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in
        Issue.record("Owner admission should read the PR summary once")
        return binding.presentation
      },
      readDetail: { id in
        await reads.record(id)
        return detail
      }, readAuthority: { _ in authority },
      refresh: { id in await refreshes.record(id) },
      runCleanup: { _ in
        Issue.record("The owner runs cleanup")
        return GitHubMergeCleanupReport(progress: cleanup, steps: [])
      }, ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in })
    )
    let token = await service.confirmMerge(binding)
    // The follow must outlast a dropped owner connection after the sheet is gone.
    await transport.dropCompleteAfterCleanupPending()
    let result = await service.merge(
      binding, confirmationID: token, workingRepositoryID: checkout, operationID: "merge",
      onCleanup: onCleanup)
    #expect(result.outcome == .applied)
    #expect(await reads.ids == [detail.summary.id])
    let completed: GitHubPullRequestMutationResult
    if pendingCleanup {
      try #require(result.ownerCleanupPending)
      #expect(result.appliedKind == .immediate)
      #expect(result.cleanupSteps.isEmpty)
      #expect(await refreshes.ids.isEmpty)
      // The background follow may already have polled again.
      #expect(
        await transport.operations.prefix(2) == [
          "github.mutation.begin:merge", "github.mutation.complete:merge",
        ])
      await transport.finishOperation()
      var reports = reports.makeAsyncIterator()
      completed = try #require(await reports.next())
      #expect(await transport.droppedCompletes == 1)
    } else {
      #expect(await transport.operations == ["github.mutation.begin:merge"])
      completed = result
    }
    #expect(await refreshes.ids == [detail.summary.id])
    #expect(completed.cleanup?.remaining == [.deleteRemoteHead])
    #expect(
      completed.cleanupSteps == [
        .init(
          step: .deleteRemoteHead, status: .skipped,
          message: "The head moved.", diagnosticCode: "head_changed")
      ])
    #expect(await runner.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.repository) == nil)
  }

  enum QueueChange: CaseIterable, Sendable {
    case checkPassed, checkStarted, anotherCheckFailed, conflict
  }

  /// A queue waits for checks itself, and takes the failures the sheet already showed.
  @Test(arguments: QueueChange.allCases)
  func ownerQueueMergeStopsOnlyForChangesThatMatter(_ change: QueueChange) async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.queueAuthority(capability: .canEnqueue, entry: nil)
    func checks(_ counts: GitHubCheckCounts, failed: String? = nil) -> GitHubCheckSummary {
      GitHubCheckSummary(
        counts: counts, headObjectID: fixture.headOID, mergeState: .blocked,
        attentionChecks: failed.map { [GitHubCheck(name: $0, outcome: .failed)] } ?? [])
    }
    let shown = checks(try GitHubCheckCounts(fail: 1, pending: 1), failed: "lint")
    let binding = try GitHubMergeConfirmationBinding(
      presentation: fixture.presentation(), checks: shown,
      authorization: .init(authority: authority, selectedMethod: nil), consequence: .deferred,
      cleanup: .init(requested: [], completed: []), cleanupBindings: nil)
    let now =
      switch change {
      case .checkPassed: checks(try GitHubCheckCounts(pass: 1, fail: 1), failed: "lint")
      case .checkStarted: checks(try GitHubCheckCounts(fail: 1, pending: 2), failed: "lint")
      case .anotherCheckFailed: checks(try GitHubCheckCounts(pass: 1, fail: 1), failed: "tests")
      case .conflict: shown
      }
    let summary = try fixture.detail(
      mergeability: change == .conflict ? .conflicting : .mergeable
    ).summary

    let isSent = try await ownerMergeIsSent(
      binding, live: .init(summary: summary, checks: now), authority: authority)
    #expect(isSent == (change == .checkPassed || change == .checkStarted))
  }

  enum LastMinuteChange: CaseIterable, Sendable {
    case checkPassed, otherDefaultMethod
    case checkFailed, checkStarted, conflict, draft, closed, push, methodTurnedOff
    var isHarmless: Bool { self == .checkPassed || self == .otherDefaultMethod }
  }

  @Test(arguments: LastMinuteChange.allCases)
  func ownerMergeStopsOnlyForChangesThatMatter(_ change: LastMinuteChange) async throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.ordinaryAuthority()
    // The sheet was read before the pull request had any checks.
    let binding = try GitHubMergeConfirmationBinding(
      presentation: fixture.presentation(), checks: fixture.detail(checkStatus: .noChecks).checks,
      authorization: .init(authority: authority, selectedMethod: .squash),
      consequence: .immediate, cleanup: .init(requested: [], completed: []), cleanupBindings: nil)
    let live =
      switch change {
      case .checkPassed, .otherDefaultMethod, .methodTurnedOff: try fixture.detail()
      case .checkFailed: try fixture.detail(checkStatus: .failing)
      case .checkStarted: try fixture.detail(checkStatus: .pending)
      case .conflict: try fixture.detail(mergeability: .conflicting, mergeState: .dirty)
      case .draft: try fixture.detail(draft: true)
      case .closed: try fixture.detail(state: .closed)
      case .push:
        try GitHubPullRequestDetail(
          summary: fixture.detailWithHeadDrift("oid", state: .open).summary,
          checks: fixture.detail().checks)
      }

    let liveAuthority =
      switch change {
      case .otherDefaultMethod:
        try fixture.ordinaryAuthority(defaultMethod: .mergeCommit)
      case .methodTurnedOff:
        try fixture.ordinaryAuthority(methods: [.mergeCommit], defaultMethod: .mergeCommit)
      default: authority
      }

    let isSent = try await ownerMergeIsSent(binding, live: live, authority: liveAuthority)
    #expect(isSent == change.isHarmless)
  }

  /// Whether the owner is asked to merge when GitHub answers the last check with `live`.
  private func ownerMergeIsSent(
    _ binding: GitHubMergeConfirmationBinding, live: GitHubPullRequestDetail,
    authority: GitHubPullRequestMergeAuthority
  ) async throws -> Bool {
    let transport = GitHubOwnerStub()
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in binding.presentation }, readDetail: { _ in live },
      readAuthority: { _ in authority },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let confirmation = await service.confirmMerge(binding)
    let result = await service.merge(
      binding, confirmationID: confirmation, workingRepositoryID: GitRepositoryID(root: "/repo"),
      operationID: "merge")
    let isSent = await transport.operations.first == "github.mutation.begin:merge"
    #expect((result.failure == .stalePresentation) == !isSent)
    return isSent
  }

  enum MergeRead: Sendable, Hashable {
    case detail
    case authority
  }

  @Test(arguments: [nil, .detail, .authority] as [MergeRead?])
  func ownerMergeOverlapsValidationAndCancelsOnReadFailure(_ failingRead: MergeRead?) async throws {
    let fixture = try GitHubMutationFixture()
    let checkout = GitRepositoryID(root: "/repo")
    let detail = try fixture.detail()
    let authority = try fixture.ordinaryAuthority()
    let cleanup = try GitHubMergeCleanupProgress(requested: [.deleteRemoteHead], completed: [])
    let binding = try GitHubMergeConfirmationBinding(
      presentation: fixture.presentation(), checks: detail.checks,
      authorization: .init(authority: authority, selectedMethod: .squash),
      consequence: .immediate, cleanup: cleanup,
      cleanupBindings: .init(
        progress: cleanup, localRepositoryID: checkout, localHead: nil, switchTarget: nil,
        remoteHead: .init(
          repositoryID: fixture.headRepository,
          fullRef: "refs/heads/feature", objectID: fixture.headOID)))
    let reads = MergeReadOverlap(failingRead: failingRead)
    let transport = GitHubOwnerStub(dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let coordinator = emptyCoordinator()
    let runner = RecordingGitHubRunner([])
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in binding.presentation },
      readDetail: { _ in
        try await reads.read(.detail)
        return detail
      },
      readAuthority: { _ in
        try await reads.read(.authority)
        return authority
      },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let confirmation = await service.confirmMerge(binding)
    let result = await GitHubEnvironmentScope.withRepository(checkout) {
      await service.merge(
        binding, confirmationID: confirmation, workingRepositoryID: checkout,
        operationID: "merge")
    }
    #expect(await reads.overlapped)
    if let failingRead {
      #expect(result.failure == .gitHubUnreadable)
      #expect(await transport.operations.isEmpty)
      #expect(await reads.cancelled == (failingRead == .detail ? .authority : .detail))
    } else {
      #expect(result.outcome == .applied)
      #expect(await transport.operations == ["github.mutation.begin:merge"])
    }
    #expect(await runner.requests.isEmpty)
  }

  private func emptyCoordinator() -> GitHubOperationCoordinator {
    GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  @Test
  func legacyRowBlocksUntilReconciliationDrainsIt() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "legacy-close", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close, localRepositoryRoot: "/repo")
    let store = GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await store.restoreUnresolved()
    let recovery = LegacyRecoveryFixture()
    let transport = GitHubOwnerStub(dropBegin: false)
    let owner = try await makeGitHubOwnerService(transport)
    let checkout = GitRepositoryID(root: "/repo")
    let intent = ServerGitHubMutation.close(
      number: 7,
      .init(
        baseRef: "refs/heads/main", headRepository: "owner/repo",
        head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40))))
    let workflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: store,
      reconcile: { record in
        guard await store.beginReconciliation(record) else { return }
        try? await store.completeReconciliation(record, outcome: recovery.next())
      })
    await #expect(throws: GitHubOwnerMutationWorkflow.Failure.legacyExcluded) {
      _ = try await workflow.submit(
        intent, repository: repository, checkout: checkout, operationID: "new-close")
    }
    #expect(await transport.operations.isEmpty)
    #expect(await store.syncDisposition(for: repository) == .reconcile(record))
    let status = try await workflow.submit(
      intent, repository: repository, checkout: checkout, operationID: "new-close")
    #expect(status.result?.outcome == .applied)
    #expect(await transport.operations == ["github.mutation.begin:new-close"])
    #expect(await store.syncDisposition(for: repository) == .ordinary)
  }
}

private actor LegacyRecoveryFixture {
  private var attempts = 0

  func next() -> GitHubMutationOutcome {
    attempts += 1
    return attempts == 1 ? .unresolved : .applied
  }
}

private func ownerCloseIntent(
  number: Int, headRepository: String = "owner/repo"
) -> ServerGitHubMutation {
  .close(
    number: number,
    .init(
      baseRef: "refs/heads/main", headRepository: headRepository,
      head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40))))
}

private actor OwnerConnectionSequence {
  var owners: [ServerGitHubService]

  init(_ owners: [ServerGitHubService]) { self.owners = owners }

  func next() -> ServerGitHubService { owners.removeFirst() }
}

private actor OwnerSummaryReads {
  private(set) var ids: [GitHubPullRequestID] = []

  func record(_ id: GitHubPullRequestID) { ids.append(id) }
}

private actor MergeReadOverlap {
  typealias Read = GitHubOwnerMutationWorkflowTests.MergeRead
  let failingRead: Read?
  private var active: Set<Read> = []
  private var scope: GitHubEnvironmentScope.Snapshot?
  private(set) var overlapped = false
  private(set) var cancelled: Read?

  init(failingRead: Read?) { self.failingRead = failingRead }

  func read(_ read: Read) async throws {
    let currentScope = try #require(GitHubEnvironmentScope.current)
    if let scope { #expect(scope === currentScope) } else { scope = currentScope }
    active.insert(read)
    if active.count == 2 { overlapped = true }
    defer { active.remove(read) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    do {
      while !overlapped, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      guard overlapped else { throw GitHubServiceError.timeout }
      if failingRead == read { throw GitHubServiceError.malformedOutput }
      if failingRead != nil { try await Task.sleep(for: .seconds(2)) }
    } catch is CancellationError {
      cancelled = read
      throw CancellationError()
    }
  }
}
