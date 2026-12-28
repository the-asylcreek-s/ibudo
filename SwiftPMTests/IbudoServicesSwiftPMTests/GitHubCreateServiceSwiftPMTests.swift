import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCreateServiceSwiftPMTests")
struct GitHubCreateServiceSwiftPMTests {
  @Test(arguments: [nil, "behind_upstream"])
  func localCreateSendsFormToOwnerAndKeepsItsAnswer(refusal: String?) async throws {
    let fixture = try CreateFixture()
    let transport = GitHubOwnerStub(dropBegin: false, refusal: refusal)
    let owner = try await makeGitHubOwnerService(transport)
    let runner = RecordingGitHubRunner([])
    let gitRunner = RecordingGitCommandRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let live = try fixture.live(fixture.localOID)
    let service = GitHubCreateService(
      executor: runner, gitRunner: gitRunner, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { fixture.policyInput },
      observeHead: { _, _ in live }, readConsequence: { _ in
        Issue.record("The owner checks for a duplicate pull request")
        return false
      },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in },
      ownerMutation: .init(client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)
    let result = await service.submit(
      authorization, title: "Title", body: Data("Body".utf8), draft: true,
      metadata: GitHubCreatePullRequestMetadata(labelNames: ["ready"]),
      operationID: "create")
    if refusal == nil {
      #expect(result.outcome == .applied)
      #expect(result.formDisposition == .clear)
      #expect(result.failure == .ownerMetadataIncomplete(nil))
    } else {
      #expect(result.outcome == .notApplied)
      #expect(result.failure == .rejected("The branch is behind its upstream. Pull first."))
    }
    #expect(await transport.operations == ["github.mutation.begin:create"])
    #expect(await gitRunner.requests.isEmpty)
    #expect(await runner.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.base) == nil)
  }

  @Test func consequenceReadbackUsesBaseRepositoryAndExactBaseHeadIdentity() async throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let identity = try GitHubCreateConsequenceIdentity(
      baseRepositoryID: base, baseRefName: "release", headRepositoryID: head,
      headFullRef: "refs/heads/topic", headObjectID: Self.objectID("a"))
    let runner = RecordingGitHubRunner([
      .success(
        Self.consequenceJSON(nodes: [
          Self.consequenceNode(base: "release", head: "topic", headRepository: "alice/repo")
        ]))
    ])

    #expect(try await GitHubService(executor: runner).createConsequence(identity))
    let request = await runner.requests.first
    #expect(request?.method == .get)
    #expect(request?.path.contains("repos/base/repo/pulls?") == true)
    #expect(request?.path.contains("base=release") == true)
    #expect(request?.body == nil)
  }

  @Test func consequenceReadbackDistinguishesZeroFromMalformedOrAmbiguousTruth() async throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let identity = try GitHubCreateConsequenceIdentity(
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/topic", headObjectID: Self.objectID("a"))
    let absent = GitHubService(
      executor: RecordingGitHubRunner([
        .success(Self.consequenceJSON(nodes: []))
      ]))
    #expect(try await absent.createConsequence(identity) == false)

    let unrelatedOnly = GitHubService(
      executor: RecordingGitHubRunner([
        .success(
          Self.consequenceJSON(nodes: [
            Self.consequenceNode(
              base: "main", head: "topic", headRepository: "alice/other")
          ]))
      ]))
    #expect(try await unrelatedOnly.createConsequence(identity) == false)

    for json in [
      Self.consequenceJSON(nodes: [
        Self.consequenceNode(
          base: "other", head: "topic", headRepository: "alice/repo")
      ]),
      Self.consequenceJSON(nodes: [
        Self.consequenceNode(
          base: "main", head: "moved", headRepository: "alice/repo")
      ]),
    ] {
      let service = GitHubService(executor: RecordingGitHubRunner([.success(json)]))
      #expect(try await service.createConsequence(identity) == false)
    }

    let competingForks = (0..<30).map {
      Self.consequenceNode(base: "main", head: "topic", headRepository: "fork\($0)/repo")
    }
    let mixed = GitHubService(
      executor: RecordingGitHubRunner([
        .success(
          Self.consequenceJSON(
            nodes: competingForks + [
              Self.consequenceNode(base: "main", head: "topic", headRepository: "alice/repo")
            ]))
      ]))
    #expect(try await mixed.createConsequence(identity))

    for oid in [String(repeating: "b", count: 40), nil] as [String?] {
      let service = GitHubService(
        executor: RecordingGitHubRunner([
          .success(
            Self.consequenceJSON(nodes: [
              Self.consequenceNode(
                base: "main", head: "topic", headRepository: "alice/repo", oid: oid)
            ]))
        ]))
      await #expect(throws: GitHubServiceError.malformedOutput) {
        try await service.createConsequence(identity)
      }
    }

    for json in [
      Self.consequenceJSON(nodes: [
        Self.consequenceNode(
          base: "", head: "topic", headRepository: "alice/other")
      ]),
      Self.consequenceJSON(nodes: [
        Self.consequenceNode(
          base: "main", head: "topic", headRepository: nil)
      ]),
      Self.consequenceJSON(nodes: [
        Self.consequenceNode(base: "main", head: "topic", headRepository: "alice/repo"),
        Self.consequenceNode(base: "main", head: "topic", headRepository: "alice/repo"),
      ]),
      "{}",
    ] {
      let service = GitHubService(executor: RecordingGitHubRunner([.success(json)]))
      await #expect(throws: GitHubServiceError.malformedOutput) {
        try await service.createConsequence(identity)
      }
    }
  }
  @Test func appliedCreateUsesExactCommandAndBodyOnlyOnStdin() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let input = try GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 3,
      localFullRef: "refs/heads/topic", localHeadObjectID: oid,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/topic", existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "team", repositoryID: head,
        remoteTrackingFullRef: "refs/remotes/team/topic",
        objectID: oid, ahead: 0, behind: 0), selectedRemote: nil)
    let live = try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/topic", objectID: oid,
      ownerKind: .user, ownerLogin: "alice")
    let runner = RecordingGitHubRunner([.success("{}")])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, true])
    let service = GitHubCreateService(
      executor: runner, gitRunner: GitProcessCommandRunner(),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { input }, observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(input, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Private title", body: Data("Private body".utf8), draft: true,
      metadata: GitHubCreatePullRequestMetadata(
        reviewerHandles: ["alice"], assigneeLogins: ["bob"], labelNames: ["enhancement"]),
      operationID: "create-1")

    #expect(result.outcome == .applied)
    #expect(result.formDisposition == .clear)
    let request = await runner.requests.first
    #expect(request?.method == .post)
    #expect(request?.path == "repos/base/repo/pulls")
    let payload = try #require(JSONSerialization.jsonObject(with: request!.body!) as? [String: Any])
    #expect(payload["body"] as? String == "Private body")
    #expect(payload["head"] as? String == "alice:topic")
    #expect(payload["draft"] as? Bool == true)
  }

  @Test func exactHeadObservationUsesNullableGraphQLRefAndOwnerIdentity() async throws {
    let repository = try GitHubRepositoryID(host: "git.example.test", nameWithOwner: "Alice/Repo")
    let oid = String(repeating: "a", count: 40)
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"repository":{"owner":{"__typename":"User","login":"Alice"},
        "ref":{"target":{"oid":"\(oid)"}}}}}
        """)
    ])

    let value = try await GitHubService(executor: runner).createHeadObservation(
      repository: repository, fullRef: "refs/heads/topic")

    #expect(value.ownerKind == .user)
    #expect(value.ownerLogin == "Alice")
    #expect(value.objectID?.rawValue == oid)
    let request = await runner.requests.first
    #expect(request?.path == "graphql")
    #expect(request?.host == "git.example.test")
    #expect(request?.body != nil)
  }

  @Test func createdPullRequestReportsRejectedMetadataAsPartialSuccess() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let runner = RecordingGitHubRunner([
      .success(#"{"number":7}"#), .failure(exitCode: 1),
    ])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, true])
    let service = GitHubCreateService(
      executor: runner, gitRunner: GitProcessCommandRunner(),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { fixture.policyInput }, observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false,
      metadata: GitHubCreatePullRequestMetadata(reviewerHandles: ["alice"]),
      operationID: "create-metadata-partial")

    #expect(result.outcome == .applied)
    #expect(
      result.failure
        == .metadataUpdateFailed(
          "The pull request was created, but some of its details could not be confirmed. Check it on GitHub."))
    #expect(result.formDisposition == .clear)
  }

  @Test func absentRefIsAuthoritativeAndOrganizationIsPreserved() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/repo")
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"repository":{"owner":{"__typename":"Organization","login":"acme"},
        "ref":null}}}
        """)
    ])

    let value = try await GitHubService(executor: runner).createHeadObservation(
      repository: repository, fullRef: "refs/heads/new")

    #expect(value.ownerKind == .organization)
    #expect(value.objectID == nil)
  }

  @Test(arguments: [false, true])
  func aFailedReadBeforeAnythingIsSentIsNotCalledStale(remoteChanged: Bool) async throws {
    let oid = Self.objectID("a")
    let fixture = try CreateFixture(localOID: oid, trackingOID: Self.objectID("b"), ahead: 1)
    let git = RecordingGitCommandRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([]), gitRunner: git, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator,
      observeLocal: {
        if remoteChanged { throw GitHubCreateLocalObservationError.remoteIdentityMismatch }
        return fixture.policyInput
      },
      observeHead: { _, _ in throw GitHubServiceError.unreachable },
      readConsequence: { _ in false }, refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: try fixture.live(Self.objectID("b"))).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "unread")

    #expect(result.failure == (remoteChanged ? .staleContext : .stateUnreadable))
    #expect(await git.requests.isEmpty)
  }

  @Test func pushUsesExactFullRefsThenRequiresCapturedHeadOnServer() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
    let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let before = try fixture.live(upstreamOID)
    let after = try fixture.input(trackingOID: oid, ahead: 0)
    let local = CreateInputSequence([fixture.policyInput, fixture.policyInput, after])
    let heads = CreateHeadSequence([before, before, try fixture.live(oid)])
    let git = RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())])
    let gh = RecordingGitHubRunner([.success("{}")])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, false, true])
    let service = GitHubCreateService(
      executor: gh, gitRunner: git, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() }, refreshLocalTruth: { _ in },
      refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "push-1")

    #expect(result.outcome == .applied)
    #expect(result.pushSucceeded)
    let request = await git.requests.first
    #expect(
      request?.arguments == [
        "push", "team", "refs/heads/topic:refs/heads/topic",
      ])
    #expect(request?.arguments.contains("--force") == false)
    #expect(request?.arguments.contains("--set-upstream") == false)
  }

  @Test func publishAcceptsSelectedRemoteBecomingMatchingUpstreamAfterPush() async throws {
    let oid = Self.objectID("a")
    let fixture = try CreateFixture(localOID: oid)
    let before = try fixture.live(nil)
    let initial = try fixture.publishInput(selectedObjectID: nil)
    let published = try fixture.input(trackingOID: oid, ahead: 0)
    let local = CreateInputSequence([initial, initial, published])
    let heads = CreateHeadSequence([before, before, try fixture.live(oid)])
    let git = RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())])
    let gh = RecordingGitHubRunner([.success("{}")])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, false, true])
    let service = GitHubCreateService(
      executor: gh, gitRunner: git, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(initial, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false,
      operationID: "publish-transition")

    #expect(result.outcome == .applied)
    #expect(result.pushSucceeded)
    #expect(await gh.requests.count == 1)
  }

  @Test func pushPreservesDifferentlyNamedLocalAndPublishedFullRefs() async throws {
    let localOID = Self.objectID("a")
    let trackingOID = Self.objectID("b")
    let fixture = try CreateFixture(
      localOID: localOID, trackingOID: trackingOID, ahead: 1,
      localFullRef: "refs/heads/local-topic",
      headFullRef: "refs/heads/published-topic")
    let before = try fixture.live(trackingOID)
    let after = try fixture.input(trackingOID: localOID, ahead: 0)
    let local = CreateInputSequence([fixture.policyInput, fixture.policyInput, after])
    let heads = CreateHeadSequence([before, before, try fixture.live(localOID)])
    let git = RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, false, true])
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([.success("{}")]), gitRunner: git,
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false,
      operationID: "renamed-upstream")

    #expect(result.outcome == .applied)
    #expect(
      await git.requests.first?.arguments == [
        "push", "team", "refs/heads/local-topic:refs/heads/published-topic",
      ])
  }

  @Test func pullRequestAppearingAfterQueueWaitRefusesPushAndCreate() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
    let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let before = try fixture.live(upstreamOID)
    let consequences = CreateConsequenceSequence([false, true])
    let git = RecordingGitCommandRunner([])
    let gh = RecordingGitHubRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: gh, gitRunner: git, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { fixture.policyInput },
      observeHead: { _, _ in before }, readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "appeared")

    #expect(result.failure == .pushFailed)
    #expect(await git.requests.isEmpty)
    #expect(await gh.requests.isEmpty)
    #expect(await coordinator.ownership(for: fixture.base) == nil)
  }

  @Test func startedFailureReconcilesAndPersistsUnresolvedBeforeRelease() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let gh = RecordingGitHubRunner([.failure(exitCode: 1, timedOut: true)])
    let persisted = DurableMutationRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { await persisted.save($0) },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false], failureCall: 3)
    let service = GitHubCreateService(
      executor: gh, gitRunner: RecordingGitCommandRunner([]),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { fixture.policyInput }, observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() }, refreshLocalTruth: { _ in },
      refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data("Body".utf8), draft: false,
      operationID: "unresolved-1")

    #expect(result.outcome == .unresolved)
    #expect(result.formDisposition == .retain)
    #expect(result.terminationBlocked == false)
    #expect(await persisted.records.count == 1)
    #expect(await coordinator.ownership(for: fixture.base)?.state == .unresolved)
    #expect(await coordinator.ownership(for: fixture.base)?.processResourcesHeld == false)
    #expect(await coordinator.begin(try fixture.record("retry")) == .excluded)
  }

  @Test func pushSuccessWithStalePostflightIsPartialAndNeverStartsCreate() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
    let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let before = try fixture.live(upstreamOID)
    let local = CreateInputSequence([
      fixture.policyInput, fixture.policyInput, fixture.policyInput,
    ])
    let heads = CreateHeadSequence([before, before, try fixture.live(oid)])
    let gh = RecordingGitHubRunner([])
    let refresh = AppliedRefreshRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: gh,
      gitRunner: RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())]),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in false }, refreshLocalTruth: { _ in await refresh.record() },
      refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "partial")

    #expect(result.pushSucceeded)
    #expect(result.failure == .staleContext)
    #expect(result.formDisposition == .retain)
    #expect(await gh.requests.isEmpty)
    #expect(await refresh.count == 1)
  }

  @Test func postPushRejectsChangedHeadOwnerBeforeCreate() async throws {
    for (kind, login) in [
      (GitHubRepositoryOwnerKind.organization, "alice"),
      (.user, "mallory"),
    ] {
      let oid = Self.objectID("a")
      let upstreamOID = Self.objectID("b")
      let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
      let before = try fixture.live(upstreamOID)
      let after = try fixture.input(trackingOID: oid, ahead: 0)
      let changedOwner = try fixture.live(oid, ownerKind: kind, ownerLogin: login)
      let local = CreateInputSequence([fixture.policyInput, fixture.policyInput, after])
      let heads = CreateHeadSequence([before, before, changedOwner])
      let gh = RecordingGitHubRunner([])
      let coordinator = GitHubOperationCoordinator(
        loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
      try await coordinator.restoreUnresolved()
      let consequences = CreateConsequenceSequence([false, false])
      let service = GitHubCreateService(
        executor: gh,
        gitRunner: RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())]),
        operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
        observeLocal: { try await local.next() },
        observeHead: { _, _ in try await heads.next() },
        readConsequence: { _ in try await consequences.next() },
        refreshLocalTruth: { _ in }, refreshApplied: { _ in })
      let authorization = try #require(
        service.authorize(fixture.policyInput, liveHead: before).authorization)

      let result = await service.submit(
        authorization, title: "Title", body: Data(), draft: false,
        operationID: "changed-owner-\(login)")

      #expect(result.pushSucceeded)
      #expect(result.failure == .staleContext)
      #expect(await gh.requests.isEmpty)
    }
  }

  @Test func postPushRejectsChangedTrackingRefForPushAndPublish() async throws {
    let oid = Self.objectID("a")
    let upstreamOID = Self.objectID("b")
    let pushFixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let pushBefore = try pushFixture.live(upstreamOID)
    let pushAfter = try pushFixture.input(
      trackingOID: oid, ahead: 0, remoteTrackingFullRef: "refs/remotes/team/other")
    try await assertStalePostPush(
      initial: pushFixture.policyInput, after: pushAfter,
      beforeLive: pushBefore, afterLive: pushFixture.live(oid), operationID: "changed-push-ref")

    let publishFixture = try CreateFixture(localOID: oid)
    let publishInitial = try publishFixture.publishInput(selectedObjectID: nil)
    let publishAfter = try publishFixture.publishInput(
      selectedObjectID: oid, remoteTrackingFullRef: "refs/remotes/team/other")
    try await assertStalePostPush(
      initial: publishInitial, after: publishAfter,
      beforeLive: publishFixture.live(nil), afterLive: publishFixture.live(oid),
      operationID: "changed-publish-ref")
  }

  @Test func pushedPersistenceFailureRetainsFormRefreshesLocalAndBlocksTermination() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
    let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let before = try fixture.live(upstreamOID)
    let after = try fixture.input(trackingOID: oid, ahead: 0)
    let local = CreateInputSequence([fixture.policyInput, fixture.policyInput, after])
    let heads = CreateHeadSequence([before, before, try fixture.live(oid)])
    let refresh = AppliedRefreshRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in throw CreateTestError.persistenceFailed },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, false], failureCall: 4)
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([.failure(exitCode: 1, timedOut: true)]),
      gitRunner: RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())]),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in await refresh.record() }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "persist-fail")

    #expect(result.outcome == nil)
    #expect(result.failure == .persistenceFailed)
    #expect(result.pushSucceeded)
    #expect(result.formDisposition == .retain)
    #expect(result.terminationBlocked)
    #expect(await refresh.count == 1)
    #expect(await coordinator.ownership(for: fixture.base)?.state == .persistingUnresolved)
    #expect(await coordinator.ownership(for: fixture.base)?.processResourcesHeld == true)
  }

  @Test func pushedNotAppliedAndUnresolvedBothRefreshLocalBranchTruth() async throws {
    for outcome in [GitHubMutationOutcome.notApplied, .unresolved] {
      let oid = try GitObjectID(String(repeating: "a", count: 40))
      let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
      let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
      let before = try fixture.live(upstreamOID)
      let after = try fixture.input(trackingOID: oid, ahead: 0)
      let local = CreateInputSequence([fixture.policyInput, fixture.policyInput, after])
      let heads = CreateHeadSequence([before, before, try fixture.live(oid)])
      let refresh = AppliedRefreshRecorder()
      let coordinator = GitHubOperationCoordinator(
        loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
      try await coordinator.restoreUnresolved()
      let consequences = CreateConsequenceSequence(
        [false, false, false, false], failureCall: outcome == .unresolved ? 4 : nil)
      let service = GitHubCreateService(
        executor: RecordingGitHubRunner([.failure(exitCode: 1)]),
        gitRunner: RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())]),
        operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
        observeLocal: { try await local.next() },
        observeHead: { _, _ in try await heads.next() },
        readConsequence: { _ in try await consequences.next() },
        refreshLocalTruth: { _ in await refresh.record() }, refreshApplied: { _ in })
      let authorization = try #require(
        service.authorize(fixture.policyInput, liveHead: before).authorization)

      let result = await service.submit(
        authorization, title: "Title", body: Data(), draft: false,
        operationID: "pushed-\(outcome)")

      #expect(result.outcome == outcome)
      #expect(result.pushSucceeded)
      #expect(result.formDisposition == .retain)
      #expect(result.terminationBlocked == false)
      #expect(await refresh.count == 1)
      #expect(
        await coordinator.ownership(for: fixture.base)?.state
          == (outcome == .unresolved ? .unresolved : nil))
    }
  }

  @Test func freshRetrySkipsSecondPushOnlyAfterObservedHeadEqualsCapturedHead() async throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let upstreamOID = try GitObjectID(String(repeating: "b", count: 40))
    let fixture = try CreateFixture(localOID: oid, trackingOID: upstreamOID, ahead: 1)
    let before = try fixture.live(upstreamOID)
    let afterInput = try fixture.input(trackingOID: oid, ahead: 0)
    let afterLive = try fixture.live(oid)
    let local = CreateInputSequence([
      fixture.policyInput, fixture.policyInput, afterInput, afterInput,
    ])
    let heads = CreateHeadSequence([before, before, afterLive, afterLive])
    let git = RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([
      false, false, false, false, false, false, true,
    ])
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([.failure(exitCode: 1), .success()]),
      gitRunner: git, operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await local.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let firstAuthorization = try #require(
      service.authorize(fixture.policyInput, liveHead: before).authorization)
    #expect(
      (await service.submit(
        firstAuthorization, title: "Title", body: Data(), draft: false,
        operationID: "retry-first")).outcome == .notApplied)
    let retryAuthorization = try #require(
      service.authorize(afterInput, liveHead: afterLive).authorization)

    let retry = await service.submit(
      retryAuthorization, title: "Title", body: Data(), draft: false,
      operationID: "retry-second")

    #expect(retry.outcome == .applied)
    #expect(retry.pushSucceeded == false)
    #expect(await git.requests.count == 1)
  }

  @Test func authoritativeNotAppliedRetainsFormAndReleasesForFreshAuthorization() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, false])
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([
        GitHubHTTPResult(statusCode: 422)
      ]),
      gitRunner: RecordingGitCommandRunner([]), operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { fixture.policyInput },
      observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() }, refreshLocalTruth: { _ in },
      refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "not-applied")

    #expect(result.outcome == .notApplied)
    #expect(result.failure == .rejected("GitHub could not confirm pull request creation."))
    #expect(result.formDisposition == .retain)
    #expect(await coordinator.ownership(for: fixture.base) == nil)
    #expect(await coordinator.begin(try fixture.record("fresh")) == .admitted)
  }

  @Test func defaultReadbackUsesExactCapturedHeadAndAppliedRefreshHook() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let runner = RecordingGitHubRunner([.failure(exitCode: 1)])
    let consequences = CreateConsequenceSequence([false, false, true])
    let refresh = AppliedRefreshRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: runner, gitRunner: RecordingGitCommandRunner([]),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { fixture.policyInput }, observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in },
      refreshApplied: { _ in await refresh.record() })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "readback")

    #expect(result.outcome == .applied)
    #expect(await refresh.count == 1)
    let requests = await runner.requests
    #expect(requests.count == 1)
    #expect(await consequences.callCount == 3)
  }

  @Test func startedCancellationStillUsesAuthoritativeAppliedReadback() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, true])
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([
        .failure(exitCode: 1, cancelled: true)
      ]), gitRunner: RecordingGitCommandRunner([]), operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { fixture.policyInput },
      observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() }, refreshLocalTruth: { _ in },
      refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "cancelled")

    #expect(result.outcome == .applied)
    #expect(result.formDisposition == .clear)
  }

  @Test func startedLostResponseIsClassifiedOnlyByExactConsequenceReadback() async throws {
    let fixture = try CreateFixture()
    let live = try fixture.live(fixture.localOID)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false, true])
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([.failure(exitCode: -1, didStart: true)]),
      gitRunner: RecordingGitCommandRunner([]), operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { fixture.policyInput },
      observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(fixture.policyInput, liveHead: live).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false,
      operationID: "lost-response")

    #expect(result.outcome == .applied)
    #expect(result.failure == nil)
    #expect(await consequences.callCount == 3)
  }

  private static func consequenceJSON(nodes: [String]) -> String {
    "[\(nodes.joined(separator: ","))]"
  }

  private static func consequenceNode(
    base: String, head: String, headRepository: String?,
    oid: String? = String(repeating: "a", count: 40)
  ) -> String {
    let repository = headRepository.map { "{\"full_name\":\"\($0)\"}" } ?? "null"
    let headRefOID = oid.map { "\"\($0)\"" } ?? "null"
    return """
      {"base":{"ref":"\(base)"},
      "head":{"ref":"\(head)","sha":\(headRefOID),"repo":\(repository)}}
      """
  }

  private static func objectID(_ character: Character) -> GitObjectID {
    try! GitObjectID(String(repeating: character, count: 40))
  }

  private func assertStalePostPush(
    initial: GitHubCreatePolicyInput, after: GitHubCreatePolicyInput,
    beforeLive: GitHubCreateHeadObservation, afterLive: GitHubCreateHeadObservation,
    operationID: String
  ) async throws {
    let local = CreateInputSequence([initial, initial, after])
    let heads = CreateHeadSequence([beforeLive, beforeLive, afterLive])
    let gh = RecordingGitHubRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let consequences = CreateConsequenceSequence([false, false])
    let service = GitHubCreateService(
      executor: gh,
      gitRunner: RecordingGitCommandRunner([.succeeded(stdout: Data(), stderr: Data())]),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await local.next() }, observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(initial, liveHead: beforeLive).authorization)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: operationID)

    #expect(result.pushSucceeded)
    #expect(result.failure == .staleContext)
    #expect(await gh.requests.isEmpty)
  }
}

private actor RecordingGitCommandRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private var results: [GitCommandResult]
  init(_ results: [GitCommandResult]) { self.results = results }
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments == ["remote", "get-url", "--push", "--all", "--", "team"] {
      return .succeeded(stdout: Data("https://github.com/alice/repo.git".utf8), stderr: Data())
    }
    requests.append(request)
    return results.removeFirst()
  }
}

private actor CreateInputSequence {
  private var values: [GitHubCreatePolicyInput]
  init(_ values: [GitHubCreatePolicyInput]) { self.values = values }
  func next() throws -> GitHubCreatePolicyInput { values.removeFirst() }
}

private actor CreateHeadSequence {
  private var values: [GitHubCreateHeadObservation]
  init(_ values: [GitHubCreateHeadObservation]) { self.values = values }
  func next() throws -> GitHubCreateHeadObservation { values.removeFirst() }
}

private actor CreateConsequenceSequence {
  private var values: [Bool]
  private let failureCall: Int?
  private(set) var callCount = 0
  init(_ values: [Bool], failureCall: Int? = nil) {
    self.values = values
    self.failureCall = failureCall
  }
  func next() throws -> Bool {
    callCount += 1
    if callCount == failureCall { throw CreateTestError.readbackUnavailable }
    return values.removeFirst()
  }
}

private actor DurableMutationRecorder {
  private(set) var records: [GitHubDurableUnresolvedMutation] = []
  func save(_ value: GitHubDurableUnresolvedMutation) { records.append(value) }
}

private actor AppliedRefreshRecorder {
  private(set) var count = 0
  func record() { count += 1 }
}

private enum CreateTestError: Error {
  case readbackUnavailable
  case persistenceFailed
}

private struct CreateFixture {
  let localOID: GitObjectID
  let trackingOID: GitObjectID
  let base: GitHubRepositoryID
  let head: GitHubRepositoryID
  let localFullRef: String
  let headFullRef: String
  let policyInput: GitHubCreatePolicyInput

  init(
    localOID: GitObjectID = try! GitObjectID(String(repeating: "a", count: 40)),
    trackingOID: GitObjectID = try! GitObjectID(String(repeating: "a", count: 40)),
    ahead: Int = 0, localFullRef: String = "refs/heads/topic",
    headFullRef: String = "refs/heads/topic"
  ) throws {
    self.localOID = localOID
    self.trackingOID = trackingOID
    base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    self.localFullRef = localFullRef
    self.headFullRef = headFullRef
    let remoteShortRef = String(headFullRef.dropFirst("refs/heads/".count))
    policyInput = try GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 2,
      localFullRef: localFullRef, localHeadObjectID: localOID,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: headFullRef, existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "team", repositoryID: head,
        remoteTrackingFullRef: "refs/remotes/team/\(remoteShortRef)",
        objectID: trackingOID, ahead: ahead, behind: 0), selectedRemote: nil)
  }

  func input(
    trackingOID: GitObjectID, ahead: Int,
    remoteTrackingFullRef: String? = nil
  ) throws -> GitHubCreatePolicyInput {
    let shortRef = String(headFullRef.dropFirst("refs/heads/".count))
    return try GitHubCreatePolicyInput(
      localRepositoryID: policyInput.localRepositoryID,
      contextGeneration: policyInput.contextGeneration,
      localFullRef: policyInput.localFullRef, localHeadObjectID: policyInput.localHeadObjectID,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: headFullRef, existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "team", repositoryID: head,
        remoteTrackingFullRef: remoteTrackingFullRef ?? "refs/remotes/team/\(shortRef)",
        objectID: trackingOID, ahead: ahead, behind: 0), selectedRemote: nil)
  }

  func publishInput(
    selectedObjectID: GitObjectID?,
    remoteTrackingFullRef: String? = nil
  ) throws -> GitHubCreatePolicyInput {
    let shortRef = String(headFullRef.dropFirst("refs/heads/".count))
    return try GitHubCreatePolicyInput(
      localRepositoryID: policyInput.localRepositoryID,
      contextGeneration: policyInput.contextGeneration,
      localFullRef: policyInput.localFullRef, localHeadObjectID: policyInput.localHeadObjectID,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: headFullRef, existingPullRequest: false, upstream: nil,
      selectedRemote: GitHubCreateRemoteObservation(
        remoteName: "team", repositoryID: head,
        remoteTrackingFullRef: remoteTrackingFullRef ?? "refs/remotes/team/\(shortRef)",
        objectID: selectedObjectID))
  }

  func live(
    _ oid: GitObjectID?, ownerKind: GitHubRepositoryOwnerKind = .user,
    ownerLogin: String = "alice"
  ) throws -> GitHubCreateHeadObservation {
    try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: headFullRef, objectID: oid,
      ownerKind: ownerKind, ownerLogin: ownerLogin)
  }

  func record(_ id: String) throws -> GitHubDurableUnresolvedMutation {
    try GitHubDurableUnresolvedMutation(
      operationID: id, kind: .create,
      target: .create(
        repositoryID: base, baseRefName: "main", head: live(localOID).identity),
      intendedConsequence: .create)
  }
}
