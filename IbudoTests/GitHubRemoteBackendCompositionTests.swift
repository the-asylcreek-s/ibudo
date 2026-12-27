import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitHubRemoteBackendCompositionTests: XCTestCase {
  func testMergeSheetLoadsShareOneGitHubContextAndLeaveTheRepositoryFree() async throws {
    let transport = GitOwnerFixture(
      identity: .init(serverID: "fixture", epoch: "epoch"), file: "file")
    await transport.requireConcurrentGitHubHTTP()
    let server = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await server.discover(path: "/repo")
    let backend = GitHubRemoteBackend(server: server, binding: try XCTUnwrap(bindings.first))
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: backend.repositoryID, repositoryID: repository, contextGeneration: 1)
    let summary = try RuntimeLaunchBootstrapGitHubTests.pullRequest(repositoryID: repository)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: binding, currentQuery: nil, pullRequest: summary, createCapability: nil)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let queue = GitOperationQueue()
    let production = GitHubProductionWorkflowCoordinator(
      executor: GitHubRoutingHTTPExecutor(),
      gitRunner: GitHubRoutingGitRunner(), operationQueue: queue, operationCoordinator: coordinator,
      runCleanup: { _ in fatalError("Unexpected cleanup") },
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: queue),
        traceRecorder: nil),
      ownerMutation: .init(
        client: { _ in throw ServerServiceError.unsupported },
        coordinator: coordinator, reconcile: { _ in }),
      backendProvider: { _ in backend })

    await production.refreshMergePresentation(.init(
      targetID: "target", authority: authority, context: .init(),
      prepare: {
        await GitHubEnvironmentScope.withRepository(backend.repositoryID, backend: backend) {
          let response = await GitHubRoutingHTTPExecutor().execute(
            GitHubHTTPRequest(host: repository.host, path: "repos/owner/repository"))
          XCTAssertEqual(response.statusCode, 200)
        }
        return nil
      }), formID: "form", context: .init())

    let acquires = await transport.leaseAcquires
    XCTAssertEqual(acquires, 0)
    let requests = await transport.githubRequests
    XCTAssertEqual(requests.filter { $0 == "github.begin" }.count, 1)
    XCTAssertEqual(requests.filter { $0 == "github.http" }.count, 2)
  }

  func testARequestedRefreshLeavesTheRepositoryFree() async throws {
    let (transport, backend) = try await leaseFixture()
    let checkout = backend.repositoryID
    let operations = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let workflow = GitHubWorkflowCoordinator(
      repositoryStore: GitHubRepositoryStore(),
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: GitOperationQueue()),
        traceRecorder: nil),
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: nil, traceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      backendProvider: { _ in backend },
      resolveRepository: { _ in
        _ = await GitHubRoutingHTTPExecutor().execute(
          GitHubHTTPRequest(host: "github.com", path: "repos/owner/repository"))
        throw GitHubServiceError.unreachable
      },
      executorReference: GitHubWorkflowExecutorReference(),
      browserHandoff: { fatalError("Unexpected browser handoff") })
    workflow.targets["target"] = .init(
      id: "target", localRepositoryID: checkout, contextGeneration: 1, workspaceTabID: "tab",
      binding: nil, currentQuery: nil, pullRequest: nil, localFullRef: nil, localHeadObjectID: nil,
      workingTreeDirty: false, publishedUpstream: nil, slice: .repository)
    workflow.localTargets["tab"] = "target"
    workflow.readyTargetIDs.insert("target")

    _ = await workflow.refresh(targetID: "target")

    let requests = await transport.githubRequests
    XCTAssertTrue(requests.contains("github.http"))
    let acquires = await transport.leaseAcquires
    XCTAssertEqual(acquires, 0)
  }

  /// It can go on to switch and delete branches.
  func testFinishingALeftoverMutationTakesTheRepositoryDuringARead() async throws {
    let (transport, backend) = try await leaseFixture()
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "leftover", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close, workingRepositoryID: backend.repositoryID)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      nil, backendProvider: { _ in backend })
    try await assembly.restoration.value
    _ = await assembly.operationCoordinator.begin(record)
    try await assembly.operationCoordinator.markUnresolved(record)

    await GitHubEnvironmentScope.withRepository(
      backend.repositoryID, backend: backend, leasePurpose: .read
    ) {
      _ = await assembly.reconcileUnresolved(record)
    }

    let acquires = await transport.leaseAcquires
    XCTAssertEqual(acquires, 1)
  }

  private func leaseFixture() async throws -> (GitOwnerFixture, GitHubRemoteBackend) {
    let transport = GitOwnerFixture(
      identity: .init(serverID: "fixture", epoch: "epoch"), file: "file")
    let server = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await server.discover(path: "/repo")
    return (transport, GitHubRemoteBackend(server: server, binding: try XCTUnwrap(bindings.first)))
  }

  func testBackendRequiresNegotiatedCapabilityAndExactEndpoint() async throws {
    let fixture = try GitHubBackendFixture()
    await fixture.transport.setSupported(false)
    let unavailable = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertNil(unavailable)
    await fixture.transport.setSupported(true)
    let backend = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertEqual(backend?.repositoryID, fixture.repository)
    XCTAssertEqual(backend?.receipt?.repositoryRoot, fixture.repository.root)
    let local = await fixture.runtime.githubBackend(
      for: GitRepositoryID(root: fixture.repository.root))
    XCTAssertNil(local)
    let other = try SSHProfileEditableDraft(displayName: "other", address: "other.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let foreign = GitRepositoryID(
      root: fixture.repository.root, endpoint: .ssh(try SSHPaneLaunchIdentity(profile: other)))
    let foreignBackend = await fixture.runtime.githubBackend(for: foreign)
    XCTAssertNil(foreignBackend)
  }

  func testRuntimeReconcileCapturesRemoteGitHubTargetAndNegotiatesAvailability() async throws {
    for supported in [false, true] {
      let fixture = try GitHubBackendFixture()
      await fixture.transport.setSupported(supported)
      let repository = fixture.repository
      let runtime = try makeRuntime(
        defaultTerminalCWD: "/work/repo",
        gitFocusedRepoResolver: { path, _ in
          .resolved(
            root: repository.root, originalPath: path, pathKind: nil, endpoint: repository.endpoint)
        })
      runtime.gitHubWorkflowCoordinator = GitHubWorkflowCoordinator(
        repositoryStore: runtime.gitHubRepositoryStore,
        focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
        operationCoordinator: runtime.gitHubOperationCoordinator,
        restoration: runtime.gitHubRestoration,
        activityEventStore: runtime.activityEventStore, traceRecorder: runtime.runtimeTraceRecorder,
        backendProvider: { id in await fixture.runtime.githubBackend(for: id) },
        executorReference: runtime.gitHubWorkflowExecutorReference,
        browserHandoff: {
          GitHubBrowserHandoff(
            destination: .systemBrowser,
            externalOpen: { _ in .accepted }, embeddedOpen: { _, _ in false })
        })

      await runtime.reconcileGitFocusedRepoRuntime()

      let tabID = runtime.workspaceTabStore.selectedTabID
      let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
      XCTAssertEqual(model.state.resolvedContext?.repositoryID, repository)
      let targetID = try XCTUnwrap(runtime.gitHubWorkflowCoordinator.localTargets[tabID])
      let ready = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)
      XCTAssertTrue(ready)
      XCTAssertEqual(
        runtime.gitHubWorkflowCoordinator.targets[targetID]?.localRepositoryID, repository)
      XCTAssertEqual(model.gitHubProjection.remoteUnavailable, !supported)
      XCTAssertEqual(
        nativeGitHubPullRequestsProjection(model).access == .remoteUnavailable, !supported)
      let probes = await fixture.transport.capabilityProbeCount
      XCTAssertGreaterThan(probes, 0)
    }
  }

  func testSavedRowsShowWhileTheConnectionCheckRuns() async throws {
    try await assertSavedRowsShowBeforeReadiness(of: GitHubBackendFixture().repository)
  }

  func testSavedRowsShowWhileUnfinishedMergesAreLookedUp() async throws {
    try await assertSavedRowsShowBeforeReadiness(of: GitRepositoryID(root: "/work/repo"))
  }

  /// Records what the panel shows when the connection check or the owner's lookup starts.
  private func assertSavedRowsShowBeforeReadiness(of repository: GitRepositoryID) async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let saved = try RuntimeLaunchBootstrapGitHubTests.pullRequest(repositoryID: repositoryID)
    let runtime = try makeRuntime(
      defaultTerminalCWD: "/work/repo",
      gitFocusedRepoResolver: { path, _ in
        .resolved(
          root: repository.root, originalPath: path, pathKind: nil, endpoint: repository.endpoint)
      })
    let tabID = runtime.workspaceTabStore.selectedTabID
    let focusedRepoStore = runtime.gitFocusedRepoRuntimeStore
    var duringCheck: GitFocusedRepoGitHubProjection?
    runtime.gitHubWorkflowCoordinator = GitHubWorkflowCoordinator(
      repositoryStore: GitHubRepositoryStore(
        readers: GitHubRepositoryReaders(
          metadata: { _ in throw GitHubRuntimeTestError.unexpectedRead },
          current: { _ in throw GitHubRuntimeTestError.unexpectedRead },
          list: { _ in throw GitHubRuntimeTestError.unexpectedRead }),
        persistence: GitHubPersistenceAdapter(
          loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
          loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
          loadList: { _, _ in GitHubCachedProjection(value: [saved], freshness: .stale) },
          saveList: { _, _, _ in },
          loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
          loadBinding: { _ in repositoryID }, saveBinding: { _, _ in })),
      focusedRepoStore: focusedRepoStore,
      operationCoordinator: runtime.gitHubOperationCoordinator,
      restoration: runtime.gitHubRestoration,
      activityEventStore: runtime.activityEventStore, traceRecorder: runtime.runtimeTraceRecorder,
      backendProvider: { @MainActor _ in
        duringCheck = focusedRepoStore.model(for: tabID)?.gitHubProjection
        return nil
      },
      ownerMutation: .init(
        client: { @MainActor _ in
          duringCheck = focusedRepoStore.model(for: tabID)?.gitHubProjection
          throw ServerServiceError.unsupported
        },
        coordinator: runtime.gitHubOperationCoordinator, reconcile: { _ in }),
      executorReference: runtime.gitHubWorkflowExecutorReference,
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser,
          externalOpen: { _ in .accepted }, embeddedOpen: { _, _ in false })
      })

    await runtime.reconcileGitFocusedRepoRuntime()
    let targetID = try XCTUnwrap(runtime.gitHubWorkflowCoordinator.localTargets[tabID])
    let ready = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)

    XCTAssertTrue(ready)
    let shown = try XCTUnwrap(duringCheck)
    XCTAssertEqual(shown.repository?.lists[.initial]?.value, [saved])
    XCTAssertNil(shown.repositoryTargetID)
    XCTAssertFalse(shown.remoteUnavailable)
  }

  func testBackendIsReusedWhileItsSourceIsCurrentAndRediscoveredAfterItLapses() async throws {
    let fixture = try GitHubBackendFixture()
    let first = await fixture.runtime.githubBackend(for: fixture.repository)
    let second = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    let reused = await fixture.transport.capabilityProbeCount
    XCTAssertEqual(reused, 1, "A current source keeps its negotiated backend")
    fixture.live = false
    let lapsed = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertNil(lapsed)
    fixture.live = true
    let rebuilt = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertNotNil(rebuilt)
    let probes = await fixture.transport.capabilityProbeCount
    XCTAssertEqual(probes, 2, "A lapsed source drops its cached backend")
  }

  func testLostConnectionDuringCapabilityProbeCannotPublishBackend() async throws {
    let fixture = try GitHubBackendFixture()
    await fixture.transport.setProbe { fixture.live = false }
    let backend = await fixture.runtime.githubBackend(for: fixture.repository)
    XCTAssertNil(backend)
  }
}

@MainActor
private final class GitHubBackendFixture {
  let repository: GitRepositoryID
  let context: ResolvedTerminalContextSnapshot
  let transport = GitHubBackendTransport()
  var live = true
  lazy var runtime: GitRepositoryExecutionRuntime = {
    let store = GitRepositoryStore()
    let runtime = GitRepositoryExecutionRuntime(
      repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store),
      captureRemote: { [unowned self] context in
        let receipt = try XCTUnwrap(
          GitRemoteExecutionReceipt(
            endpoint: repository.endpoint, terminalTarget: context.contextTarget))
        return .init(receipt: receipt, transport: transport, isCurrent: { [unowned self] in live })
      })
    runtime.remoteRecoveryContexts = { [unowned self] endpoint in
      live && endpoint == repository.endpoint ? [context] : []
    }
    return runtime
  }()
  init() throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "fixture", address: "github-test.invalid"
    )
    .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    repository = GitRepositoryID(
      root: "/work/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    context = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace", workspaceTabID: "tab", paneContentID: "source",
      paneKind: .sshTerminal, resolvedAt: Date(), remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: UUID().uuidString,
      remoteCWD: RemoteLocation(
        authority: "github-test.invalid", path: "/elsewhere", trust: .reported),
      cwdSource: .sshRemote)
  }
}

private actor GitHubBackendTransport: GitRemoteTransporting, GitHubRemoteTransporting {
  private var supported = true
  private(set) var capabilityProbeCount = 0
  private var probe: (@MainActor @Sendable () -> Void)?
  func setSupported(_ value: Bool) { supported = value }
  func setProbe(_ value: @escaping @MainActor @Sendable () -> Void) { probe = value }
  func supportsGitHub(receipt: GitRemoteExecutionReceipt) async -> Bool {
    capabilityProbeCount += 1
    await probe?()
    return supported
  }
  func performGitHub(
    _ request: GitHubRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data
  ) async throws -> GitHubRemoteResponse {
    throw GitRemoteTransportError.unavailable
  }
  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    guard request.method == .discover, request.cwd == "/work/repo" else {
      throw GitRemoteTransportError.invalidRepository
    }
    let json = """
      {"repositories":[{"root":"/work/repo","token":"binding"}],"exitCode":0,"didStart":false,
      "timedOut":false,"cancelled":false,"stdoutTruncated":false,"stderrTruncated":false}
      """
    return .init(result: try JSONDecoder().decode(GitRemoteResult.self, from: Data(json.utf8)))
  }
}
