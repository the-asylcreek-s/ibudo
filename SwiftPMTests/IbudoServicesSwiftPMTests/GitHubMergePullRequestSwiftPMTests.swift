import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubMergePullRequestSwiftPMTests")
struct GitHubMergePullRequestSwiftPMTests {
  @Test
  func confirmationBindsPresentationChecksAuthorityConsequenceAndCleanup() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBinding()
    let authority = GitHubMutationConfirmationAuthority()
    let token = await authority.issue(.merge(binding))

    #expect(await authority.consume(token, matching: .merge(binding)) == .authorized)
    #expect(await authority.consume(token, matching: .merge(binding)) == .replayed)
  }

  @Test func ordinaryMutationBindsExpectedHeadAndMethod() async throws {
    let fixture = try GitHubMutationFixture()
    let executor = RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), .success()])
    _ = await GitHubService(executor: executor).mergePullRequest(
      try fixture.summary().id,
      headObjectID: fixture.headOID, authorization: .ordinary(.squash))
    let request = try #require(await executor.requests.last)
    let payload = try #require(JSONSerialization.jsonObject(with: request.body!) as? [String: Any])
    #expect((payload["query"] as? String)?.contains("mergePullRequest") == true)
    let variables = try #require(payload["variables"] as? [String: [String: String]])
    #expect(variables["input"]?["expectedHeadOid"] == fixture.headOID.rawValue)
    #expect(variables["input"]?["mergeMethod"] == "SQUASH")
  }

  @Test(arguments: [
    GitHubCheckOverallStatus.failing, .pending, .unknown, .cancelled,
  ])
  func ordinaryImmediatePolicyRejectsNonconclusiveChecks(_ status: GitHubCheckOverallStatus)
    throws
  {
    let fixture = try GitHubMutationFixture()
    let detail = try fixture.detail(checkStatus: status)
    let authority = try fixture.ordinaryAuthority()
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: detail, authority: authority, selectedMethod: .squash,
        consequence: .immediate) == nil)
  }

  @Test
  func ordinaryImmediatePolicyRequiresOpenNondraftMergeableCleanTruth() throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.ordinaryAuthority()
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: try fixture.detail(), authority: authority, selectedMethod: .squash,
        consequence: .immediate) != nil)
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: try fixture.detail(mergeState: .behind), authority: authority,
        selectedMethod: .squash, consequence: .immediate) == nil)
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: try fixture.detail(mergeability: .conflicting), authority: authority,
        selectedMethod: .squash, consequence: .immediate) == nil)
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: try fixture.detail(draft: true), authority: authority,
        selectedMethod: .squash, consequence: .immediate) == nil)
  }

  /// GitHub reports a pull request with skipped checks as clean.
  @Test
  func skippedChecksDoNotStopTheMerge() throws {
    let fixture = try GitHubMutationFixture()
    let detail = try fixture.detail(checkStatus: .skipping)
    #expect(
      GitHubPullRequestMergePolicy.blockers(summary: detail.summary, checks: detail.checks) == [])
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: detail, authority: try fixture.ordinaryAuthority(), selectedMethod: .squash,
        consequence: .immediate) != nil)
  }

  @Test
  func blockersNameWhatStopsTheMerge() throws {
    let fixture = try GitHubMutationFixture()
    func blockers(_ detail: GitHubPullRequestDetail) -> [GitHubMergeBlocker] {
      GitHubPullRequestMergePolicy.blockers(summary: detail.summary, checks: detail.checks)
    }
    #expect(blockers(try fixture.detail()) == [])
    #expect(
      blockers(try fixture.detail(mergeState: .blocked, reviewDecision: .reviewRequired))
        == [.reviewRequired])
    #expect(
      blockers(
        try fixture.detail(
          mergeState: .blocked, reviewDecision: .changesRequested, checkStatus: .pending))
        == [.changesRequested, .checksRunning(done: 0, total: 1)])
    #expect(blockers(try fixture.detail(mergeability: .conflicting)) == [.conflicts])
    #expect(blockers(try fixture.detail(mergeState: .behind)) == [.behind])
    #expect(blockers(try fixture.detail(mergeState: .blocked)) == [.blockedByRules])
    #expect(
      blockers(try fixture.detail(checkStatus: .failing)) == [.checksFailing(failed: 1, total: 1)])
    // A source that does not report the merge state cannot clear an ordinary merge.
    #expect(blockers(try fixture.detail(mergeState: nil)) == [.checkingMergeability])
    #expect(
      GitHubPullRequestMergePolicy.authorize(
        detail: try fixture.detail(mergeState: nil), authority: try fixture.ordinaryAuthority(),
        selectedMethod: .squash, consequence: .immediate) == nil)
    // GitHub reports clean, so a stale review decision does not block.
    #expect(blockers(try fixture.detail(reviewDecision: .reviewRequired)) == [])
    // A row read right after a push says unknown until its list is read again; clean settles it.
    #expect(blockers(try fixture.detail(mergeability: .unknown)) == [])
  }

  @Test
  func noBlockersExactlyWhenTheClickWouldBeAuthorized() throws {
    let fixture = try GitHubMutationFixture()
    let authority = try fixture.ordinaryAuthority()
    for mergeState in [GitHubPullRequestMergeState.clean, .blocked, .behind, .unstable, .unknown] {
      for mergeability in [GitHubPullRequestMergeability.mergeable, .conflicting, .unknown] {
        for checkStatus in GitHubCheckOverallStatus.allCases {
          for draft in [false, true] {
            let detail = try fixture.detail(
              draft: draft, mergeability: mergeability, mergeState: mergeState,
              reviewDecision: .reviewRequired, checkStatus: checkStatus)
            let authorized =
              GitHubPullRequestMergePolicy.authorize(
                detail: detail, authority: authority, selectedMethod: .squash,
                consequence: .immediate) != nil
            let blockers = GitHubPullRequestMergePolicy.blockers(
              summary: detail.summary, checks: detail.checks)
            #expect(blockers.isEmpty == authorized, "\(mergeState) \(mergeability) \(checkStatus)")
          }
        }
      }
    }
  }

  @Test(arguments: [
    GitHubHTTPResult.success(),
    .failure(exitCode: 1),
    .failure(exitCode: 1, timedOut: true),
    .failure(exitCode: 1, cancelled: true),
    .failure(exitCode: -1),
  ])
  func everyStartedMergeResultUsesMergedReadback(_ commandResult: GitHubHTTPResult)
    async throws
  {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBinding()
    let open = try fixture.detail(checkStatus: .noChecks)
    let merged = try fixture.detail(state: .merged, checkStatus: .noChecks)
    let details = GitHubDetailSequence([open, merged])
    let runner = RecordingGitHubRunner([.success(#"{"node_id":"PR_node"}"#), commandResult])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator,
      readPresentation: { _ in binding.presentation },
      readDetail: { try await details.next($0) },
      readAuthority: { _ in binding.authorization.authority })
    let token = await service.confirmMerge(binding)
    let result = await service.merge(
      binding, confirmationID: token, localRepositoryRoot: "/repo",
      operationID: UUID().uuidString)
    #expect(result.outcome == .applied)
    #expect(result.appliedKind == .immediate)
  }
}

struct GitHubMutationFixture {
  let repository: GitHubRepositoryID
  let headRepository: GitHubRepositoryID
  let headOID: GitObjectID
  let localOID: GitObjectID

  init() throws {
    repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    headRepository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    headOID = try GitObjectID("0123456789012345678901234567890123456789")
    localOID = try GitObjectID("abcdefabcdefabcdefabcdefabcdefabcdefabcd")
  }

  func summary(state: GitHubPullRequestState = .open, draft: Bool = false)
    throws -> GitHubPullRequestSummary
  {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: 7), title: "Exact title",
      state: state, isDraft: draft, baseRefName: "main", headRefName: "feature",
      headObjectID: headOID, headRepositoryID: headRepository, crossRepository: .yes,
      mergeability: .mergeable,
      url: URL(string: "https://github.com/acme/widgets/pull/7")!,
      updatedAt: Date(timeIntervalSince1970: 1))
  }

  func presentation() throws -> GitHubPullRequestPresentationIdentity {
    try GitHubPullRequestPresentationIdentity(
      summary: summary(), acceptedTargetID: "accepted-7", contextGeneration: 4)
  }

  func mergeBinding() throws -> GitHubMergeConfirmationBinding {
    let authority = try ordinaryAuthority()
    return try GitHubMergeConfirmationBinding(
      presentation: presentation(),
      checks: GitHubCheckSummary(counts: GitHubCheckCounts(), mergeState: .clean),
      authorization: GitHubMergeAuthorizationBinding(
        authority: authority, selectedMethod: .squash), consequence: .immediate,
      cleanup: GitHubMergeCleanupProgress(requested: [], completed: []),
      cleanupBindings: nil)
  }

  func ordinaryAuthority(
    methods: Set<GitHubMergeMethod> = [.mergeCommit, .squash],
    defaultMethod: GitHubMergeMethod = .squash
  ) throws -> GitHubPullRequestMergeAuthority {
    try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: methods, defaultMethod: defaultMethod))
  }

  func detail(
    state: GitHubPullRequestState = .open, draft: Bool = false,
    mergeability: GitHubPullRequestMergeability = .mergeable,
    mergeState: GitHubPullRequestMergeState? = .clean,
    reviewDecision: GitHubReviewDecision? = nil,
    checkStatus: GitHubCheckOverallStatus = .passing
  ) throws -> GitHubPullRequestDetail {
    let counts: GitHubCheckCounts
    switch checkStatus {
    case .noChecks: counts = try GitHubCheckCounts()
    case .passing: counts = try GitHubCheckCounts(pass: 1)
    case .failing: counts = try GitHubCheckCounts(fail: 1)
    case .pending: counts = try GitHubCheckCounts(pending: 1)
    case .unknown: counts = try GitHubCheckCounts(unknown: 1)
    case .cancelled: counts = try GitHubCheckCounts(cancelled: 1)
    case .skipping: counts = try GitHubCheckCounts(skipping: 1)
    }
    let value = try summary(state: state, draft: draft)
    let adjusted = try GitHubPullRequestSummary(
      id: value.id, title: value.title, state: value.state, isDraft: value.isDraft,
      baseRefName: value.baseRefName, headRefName: value.headRefName,
      headObjectID: value.headObjectID, headRepositoryID: value.headRepositoryID,
      crossRepository: value.crossRepository, mergeability: mergeability,
      reviewDecision: reviewDecision, url: value.url,
      updatedAt: value.updatedAt)
    return GitHubPullRequestDetail(
      summary: adjusted, checks: GitHubCheckSummary(counts: counts, mergeState: mergeState))
  }
}
