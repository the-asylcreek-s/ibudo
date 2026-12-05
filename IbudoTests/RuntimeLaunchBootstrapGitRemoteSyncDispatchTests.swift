import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncDispatchTests: XCTestCase {
  func testCapturedPanelDispatchDoesNotRetargetToCurrentRepository() async throws {
    let setup = try await makeSetup()
    let secondRepository = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: setup.repository)
      try? FileManager.default.removeItem(at: secondRepository)
    }
    let shared = try GitRemoteName("shared")
    let model = try focusedGitModel(in: setup.runtime)
    let firstSnapshot = remoteSyncSnapshot(
      repositoryID: setup.context.repositoryID,
      objectID: setup.objectID,
      remotes: [shared])
    model.replaceStateForTesting(
      .resolved(replacingSnapshot(setup.context, snapshot: firstSnapshot)))
    let capturedContext = setup.runtime.currentActionContext()
    let secondRoot = canonicalPath(secondRepository)
    let secondContext = retargetedContext(
      setup.context,
      repoRoot: secondRoot,
      snapshot: remoteSyncSnapshot(
        repositoryID: GitRepositoryID(root: secondRoot),
        objectID: setup.objectID,
        remotes: [shared]))
    model.replaceStateForTesting(.resolved(secondContext))

    let completion = expectation(description: "captured remote dispatch completes")
    var result: ActionDispatchResult?
    dispatchCapturedGitPanelAction(
      ActionRequest(id: "git.fetch", payload: ["remote": .string(shared.rawValue)]),
      context: capturedContext,
      runtime: setup.runtime,
      tracing: nativeWorkspaceTabGitRemoteSyncTraceContext(runtime: setup.runtime)
    ) {
      result = $0
      completion.fulfill()
    }
    await fulfillment(of: [completion], timeout: 2)

    XCTAssertEqual(
      result,
      .unavailable(GitRemoteSyncActionHandlers.staleContext()))
    XCTAssertNil(
      setup.runtime.gitRuntimeCoordinator.remoteSyncWorkflowCoordinator?
        .projection(for: secondContext.repositoryID)?.pending)
    let events = try setup.runtime.activityEventStore.recent(
      limit: 10,
      filter: ActivityEventFilter(actionID: "git.fetch"))
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.draft.category, .git)
    XCTAssertEqual(events.first?.draft.status, .blocked)
    XCTAssertEqual(events.first?.draft.diagnosticCode, "git_remote_stale")
    XCTAssertEqual(events.first?.draft.context.repoPath, capturedContext.repo?.root)
    XCTAssertNotEqual(events.first?.draft.context.repoPath, secondRoot)
    XCTAssertNotEqual(events.first?.draft.context.cwd, secondRoot)
  }

  func testDispatchPreservesFreshAuthorityPolicyRefusals() async throws {
    let setup = try await makeSetup()
    defer { try? FileManager.default.removeItem(at: setup.repository) }
    let origin = try GitRemoteName("origin")
    let evil = try GitRemoteName("-evil")
    let missingTracking = GitRemoteSyncUpstream(
      remoteName: origin, remoteFullRef: try GitFullRef("refs/heads/main"),
      remoteTrackingFullRef: nil, remoteTrackingObjectID: nil)
    let optionLike = GitRemoteSyncUpstream(
      remoteName: evil, remoteFullRef: try GitFullRef("refs/heads/main"),
      remoteTrackingFullRef: try GitFullRef("refs/remotes/-evil/main"),
      remoteTrackingObjectID: setup.trackingObjectID)
    let cases: [(GitRemoteSyncAuthority, GitRemoteSyncUnavailableReason)] = [
      (
        authority(setup, remotes: [evil], upstream: optionLike),
        .optionLikePullRemote
      ),
      (authority(setup, remotes: [origin], upstream: nil), .noUpstream),
      (
        authority(setup, remotes: [origin], upstream: missingTracking),
        .missingUpstreamTrackingRef
      ),
    ]

    for (authority, reason) in cases {
      let coordinator = actionCoordinator(
        setup,
        authorityProvider: FixedGitRemoteSyncAuthority(authority: authority),
        workflow: rejectingWorkflow(contextGeneration: setup.context.contextGeneration))
      let result = await coordinator.dispatchRemoteSyncAction(
        .pull, context: setup.actionContext)

      XCTAssertEqual(
        result,
        .unavailable(GitRemoteSyncActionHandlers.unavailable(reason)))
    }
  }

  func testDelayedAuthorityBusyAdmissionRecordsOneFinalFetchActivity() async throws {
    let setup = try await makeSetup()
    defer { try? FileManager.default.removeItem(at: setup.repository) }
    let executionGate = RemoteSyncExecutionGate()
    let traceLines = TraceTestLineSink()
    let recorder = GitRemoteSyncActivityRecorder(
      store: setup.runtime.activityEventStore,
      traceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue))
    let workflow = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        await executionGate.suspend()
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_succeeded", diagnosticMessage: "Completed.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in setup.context.contextGeneration },
      refresh: { _, _ in .acceptedUnchanged }, activityRecorder: recorder)
    let authorityGate = DelayedGitRemoteSyncAuthority(
      authority: authority(
        setup, remotes: [try GitRemoteName("origin")],
        upstream: setup.upstream))
    let coordinator = actionCoordinator(
      setup, authorityProvider: authorityGate, workflow: workflow)
    let handlers = remoteSyncHandlers(coordinator)
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(remoteSyncActions: handlers))
    let request = ActionRequest(id: "git.fetch")
    let dispatch = Task {
      try await dispatcher.dispatchAsync(request, context: setup.actionContext)
    }

    try await authorityGate.waitUntilSuspended()
    XCTAssertTrue(
      workflow.start(workflowRequest(setup, action: .push)).accepted)
    try await executionGate.waitUntilSuspended()
    await authorityGate.resume()
    let result = try await dispatch.value
    XCTAssertEqual(
      result,
      .unavailable(GitRemoteSyncActionHandlers.unavailable(.busy)))
    _ = recordUserDispatchOutcome(
      result, request: request, context: setup.actionContext, traceContext: nil,
      sinks: UserDispatchOutcomeSinks(
        activityEventStore: setup.runtime.activityEventStore,
        runtimeTraceRecorder: setup.runtime.runtimeTraceRecorder,
        lifecycleRecorder: AppLifecycleLogger.shared))

    let events = try setup.runtime.activityEventStore.recent(
      limit: 10, filter: ActivityEventFilter(actionID: "git.fetch"))
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.draft.category, .git)
    XCTAssertEqual(events.first?.draft.status, .blocked)
    XCTAssertEqual(events.first?.draft.diagnosticCode, "git_remote_operation_active")
    XCTAssertEqual(events.first?.draft.context.repoPath, setup.actionContext.repo?.root)
    let fetchTrace = traceLines.lines.filter { $0.contains("\"action\":\"fetch\"") }
    let requested = try XCTUnwrap(
      fetchTrace.firstIndex { $0.contains("git.remote.requested") })
    let rejected = try XCTUnwrap(
      fetchTrace.firstIndex { $0.contains("git.remote.preflight_rejected") })
    XCTAssertLessThan(requested, rejected)

    await executionGate.resume()
    await workflow.waitForIdle()
  }

  func testDispatchKeepsStaleForExactSelectedRemoteMismatch() async throws {
    let setup = try await makeSetup()
    defer { try? FileManager.default.removeItem(at: setup.repository) }
    let origin = try GitRemoteName("origin")
    let backup = try GitRemoteName("backup")
    let coordinator = actionCoordinator(
      setup,
      authorityProvider: FixedGitRemoteSyncAuthority(
        authority: authority(setup, remotes: [backup], upstream: nil)),
      workflow: rejectingWorkflow(contextGeneration: setup.context.contextGeneration))

    let result = await coordinator.dispatchRemoteSyncAction(
      .fetch(origin), context: setup.actionContext)

    XCTAssertEqual(result, .unavailable(GitRemoteSyncActionHandlers.staleContext()))
  }

  func testExplicitFetchRemoteOverridesUpstreamButPullKeepsItsRefusal() async throws {
    let setup = try await makeSetup(extraRemotes: ["backup"])
    defer { try? FileManager.default.removeItem(at: setup.repository) }
    let origin = try GitRemoteName("origin")
    let backup = try GitRemoteName("backup")
    let resolve = { (id: ActionID, remote: String) in
      setup.runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: id, payload: ["remote": .string(remote)]), context: setup.actionContext)
    }

    XCTAssertEqual(resolve("git.fetch", "backup"), .accepted(.fetch(backup)))
    XCTAssertEqual(resolve("git.fetch", "origin"), .accepted(.fetch(origin)))
    XCTAssertEqual(
      resolve("git.fetch", "gone"), .rejected(GitRemoteSyncActionHandlers.remoteNotConfigured()))
    XCTAssertEqual(
      resolve("git.pull", "backup"), .rejected(GitRemoteSyncActionHandlers.remoteNotConfigured()))
  }

  func testDispatchAdmitsFetchOfAConfiguredRemoteOtherThanTheUpstream() async throws {
    let setup = try await makeSetup(extraRemotes: ["backup"])
    defer { try? FileManager.default.removeItem(at: setup.repository) }
    let origin = try GitRemoteName("origin")
    let backup = try GitRemoteName("backup")
    let workflow = GitRemoteSyncWorkflowCoordinator(
      execute: { _, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .notStarted, outcome: .stale,
          diagnosticCode: "git_remote_stale", diagnosticMessage: "Stale.",
          localRefreshEffect: nil)
      }, currentGeneration: { _ in setup.context.contextGeneration },
      refresh: { _, _ in .acceptedUnchanged })
    let coordinator = actionCoordinator(
      setup,
      authorityProvider: FixedGitRemoteSyncAuthority(
        authority: authority(setup, remotes: [origin, backup], upstream: setup.upstream)),
      workflow: workflow)

    let result = await coordinator.dispatchRemoteSyncAction(
      .fetch(backup), context: setup.actionContext)
    await workflow.waitForIdle()

    XCTAssertEqual(result, .succeeded)
  }

  private func makeSetup(extraRemotes: [String] = []) async throws -> RemoteSyncDispatchSetup {
    let repository = try makeGitRepository()
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let origin = try GitRemoteName("origin")
    let remotes = try [origin] + extraRemotes.map { try GitRemoteName($0) }
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingObjectID = try GitObjectID(String(repeating: "b", count: 40))
    let trackingRef = try GitFullRef("refs/remotes/origin/main")
    let upstream = GitRemoteSyncUpstream(
      remoteName: origin, remoteFullRef: try GitFullRef("refs/heads/main"),
      remoteTrackingFullRef: trackingRef, remoteTrackingObjectID: trackingObjectID)
    let branches = [
      GitBranchEntry(
        fullRefName: "refs/heads/main", displayName: "main", kind: .local,
        objectID: objectID, upstreamFullRefName: trackingRef.rawValue,
        upstreamDisplayName: "origin/main", isCurrent: true),
      GitBranchEntry(
        fullRefName: trackingRef.rawValue, displayName: "origin/main",
        kind: .remoteTracking, objectID: trackingObjectID, remoteName: origin.rawValue),
    ]
    model.replaceStateForTesting(
      .resolved(
        replacingSnapshot(
          context,
          snapshot: GitRepositorySnapshot(
            repositoryID: context.repositoryID, displayName: "repo",
            branch: GitBranchSnapshot(
              currentName: "main", upstreamName: "origin/main",
              upstreamRemoteName: origin,
              upstreamRemoteFullRef: try GitFullRef("refs/heads/main"),
              upstreamTrackingFullRef: trackingRef,
              upstreamTrackingObjectID: trackingObjectID),
            branches: branches,
            configuredRemoteNames: remotes,
            availability: GitRepositoryAvailability(state: .available)))))
    return RemoteSyncDispatchSetup(
      repository: repository, runtime: runtime, context: context,
      actionContext: runtime.currentActionContext(), objectID: objectID,
      trackingObjectID: trackingObjectID, upstream: upstream)
  }

  private func actionCoordinator(
    _ setup: RemoteSyncDispatchSetup,
    authorityProvider: any GitRemoteSyncAuthorityAcquiring,
    workflow: GitRemoteSyncWorkflowCoordinator
  ) -> GitRuntimeCoordinator {
    GitRuntimeCoordinator(
      workspaceStore: setup.runtime.workspaceStore,
      gitFocusedRepoRuntimeStore: setup.runtime.gitFocusedRepoRuntimeStore,
      refreshCoordinator: GitRefreshCoordinator(
        resolveLayout: { _, _ in throw GitRepositoryWatchContractError.repositoryMismatch },
        startWatching: { _ in fatalError("Unexpected remote-sync test watch") },
        submit: { _, _, _ in }, removeAllDemand: { _ in }),
      bonsplitWorkspaceTabSurfaceRegistry:
        setup.runtime.bonsplitWorkspaceTabSurfaceRegistry,
      runtimeTraceRecorder: setup.runtime.runtimeTraceRecorder,
      activityEventStore: setup.runtime.activityEventStore,
      remoteSyncWorkflowCoordinator: workflow,
      acquireRemoteSyncAuthority: authorityProvider)
  }

  private func remoteSyncHandlers(
    _ coordinator: GitRuntimeCoordinator
  ) -> GitRemoteSyncActionHandlers {
    GitRemoteSyncActionHandlers(
      resolve: { request, context in
        guard Thread.isMainThread else {
          return .rejected(GitRemoteSyncActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          coordinator.resolveRemoteSyncAction(request, context: context)
        }
      },
      dispatch: { action, context in
        await coordinator.dispatchRemoteSyncAction(action, context: context)
      })
  }

  private func authority(
    _ setup: RemoteSyncDispatchSetup,
    remotes: [GitRemoteName],
    upstream: GitRemoteSyncUpstream?
  ) -> GitRemoteSyncAuthority {
    GitRemoteSyncAuthority(
      repositoryID: setup.context.repositoryID,
      contextGeneration: setup.context.contextGeneration,
      localFullRef: try! GitFullRef("refs/heads/main"), localObjectID: setup.objectID,
      configuredRemoteNames: remotes, upstream: upstream,
      preCommandRemoteObservation: nil)
  }

  private func workflowRequest(
    _ setup: RemoteSyncDispatchSetup,
    action: GitRemoteSyncAction
  ) -> GitRemoteSyncWorkflowRequest {
    GitRemoteSyncWorkflowRequest(
      workspaceID: setup.context.workspaceID,
      workspaceTabID: setup.context.workspaceTabID,
      sourcePaneContentID: setup.context.sourcePaneContentID,
      authority: authority(
        setup, remotes: [try! GitRemoteName("origin")], upstream: setup.upstream),
      action: action)
  }

  private func rejectingWorkflow(
    contextGeneration: Int
  ) -> GitRemoteSyncWorkflowCoordinator {
    GitRemoteSyncWorkflowCoordinator(
      execute: { _, _, _, _ in
        XCTFail("Refused dispatch reached the remote-sync workflow")
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .notStarted, outcome: .stale,
          diagnosticCode: "git_remote_stale", diagnosticMessage: "Stale.",
          localRefreshEffect: nil)
      }, currentGeneration: { _ in contextGeneration },
      refresh: { _, _ in .acceptedUnchanged })
  }

  private func replacingSnapshot(
    _ context: GitFocusedRepoContext,
    snapshot: GitRepositorySnapshot
  ) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      sourcePaneTitle: context.sourcePaneTitle, sourcePaneIndex: context.sourcePaneIndex,
      localCWD: context.localCWD, cwdSource: context.cwdSource,
      terminalProviderGeneration: context.terminalProviderGeneration,
      repositoryID: context.repositoryID, repoRoot: context.repoRoot,
      pathKind: context.pathKind, snapshot: snapshot, resolvedAt: context.resolvedAt,
      requestID: context.requestID, contextGeneration: context.contextGeneration)
  }

  private func retargetedContext(
    _ context: GitFocusedRepoContext,
    repoRoot: String,
    snapshot: GitRepositorySnapshot
  ) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      sourcePaneTitle: context.sourcePaneTitle,
      sourcePaneIndex: context.sourcePaneIndex,
      localCWD: repoRoot,
      cwdSource: context.cwdSource,
      terminalProviderGeneration: context.terminalProviderGeneration.map { $0 + 1 },
      repositoryID: snapshot.repositoryID,
      repoRoot: repoRoot,
      pathKind: context.pathKind,
      snapshot: snapshot,
      resolvedAt: context.resolvedAt,
      requestID: GitRequestID(UUID().uuidString),
      contextGeneration: context.contextGeneration + 1)
  }

  private func remoteSyncSnapshot(
    repositoryID: GitRepositoryID,
    objectID: GitObjectID,
    remotes: [GitRemoteName]
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: "repo",
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main",
          displayName: "main",
          kind: .local,
          objectID: objectID,
          isCurrent: true)
      ],
      configuredRemoteNames: remotes,
      availability: GitRepositoryAvailability(state: .available))
  }
}

@MainActor
private struct RemoteSyncDispatchSetup {
  let repository: URL
  let runtime: IbudoRuntime
  let context: GitFocusedRepoContext
  let actionContext: ActionContextSnapshot
  let objectID: GitObjectID
  let trackingObjectID: GitObjectID
  let upstream: GitRemoteSyncUpstream
}

private struct FixedGitRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring {
  let authority: GitRemoteSyncAuthority

  func acquire(
    repoRoot: String,
    contextGeneration: Int,
    requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    _ = (repoRoot, contextGeneration, requestID)
    return authority
  }
}

private actor DelayedGitRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring {
  let authority: GitRemoteSyncAuthority
  private var isSuspended = false
  private var continuation: CheckedContinuation<Void, Never>?

  init(authority: GitRemoteSyncAuthority) {
    self.authority = authority
  }

  func acquire(
    repoRoot: String,
    contextGeneration: Int,
    requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    _ = (repoRoot, contextGeneration, requestID)
    await withCheckedContinuation { continuation in
      isSuspended = true
      self.continuation = continuation
    }
    return authority
  }

  func waitUntilSuspended(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("remote sync gate to suspend", file: file, line: line) {
      isSuspended
    }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

private actor RemoteSyncExecutionGate {
  private var isSuspended = false
  private var continuation: CheckedContinuation<Void, Never>?

  func suspend() async {
    await withCheckedContinuation { continuation in
      isSuspended = true
      self.continuation = continuation
    }
  }

  func waitUntilSuspended(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("remote sync gate to suspend", file: file, line: line) {
      isSuspended
    }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}
