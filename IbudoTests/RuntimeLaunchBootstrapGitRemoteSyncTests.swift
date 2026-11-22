import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncTests: XCTestCase {
  func testSuppressesSameRepositoryRequestsWhileDifferentRepositoriesRunConcurrently()
    async throws
  {
    let executions = GitRemoteSyncExecutionProbe()
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, authority, _, _ in
        await executions.begin(authority.repositoryID)
        try? await Task.sleep(for: .milliseconds(50))
        await executions.end(authority.repositoryID)
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_succeeded", diagnosticMessage: "Completed.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      },
      currentGeneration: { _ in 1 },
      refresh: { _, _ in .acceptedUnchanged })
    let first = coordinator.start(Self.request(root: "/tmp/remote-a"))
    let duplicate = coordinator.start(Self.request(root: "/tmp/remote-a"))
    let other = coordinator.start(Self.request(root: "/tmp/remote-b"))

    XCTAssertTrue(first.accepted)
    XCTAssertFalse(duplicate.accepted)
    XCTAssertTrue(other.accepted)
    await coordinator.waitForIdle()
    let executionCount = await executions.executionCount()
    let maximumConcurrentCount = await executions.maximumConcurrentCount()
    XCTAssertEqual(executionCount, 2)
    XCTAssertEqual(maximumConcurrentCount, 2)
  }

  func testRejectsCapturedGenerationAfterRepositoryReturnsAtNewGeneration() throws {
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { _, _, _, _ in
        XCTFail("Stale work reached the service")
        return .stale
      },
      currentGeneration: { _ in 3 }, refresh: { _, _ in .acceptedUnchanged })

    let admission = coordinator.start(Self.request(root: "/tmp/remote-a", generation: 1))

    XCTAssertFalse(admission.accepted)
    XCTAssertEqual(admission.outcome, .stale)
  }

  func testPublishesOutcomeOnlyAfterAcceptedRefresh() async throws {
    var events: [String] = []
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_succeeded", diagnosticMessage: "Completed.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 },
      refresh: { _, _ in
        events.append("refresh")
        return .acceptedUnchanged
      },
      projectionChanged: { _, projection in
        if projection.lastInlineOutcome != nil { events.append("outcome") }
      })

    XCTAssertTrue(coordinator.start(Self.request(root: "/tmp/remote-a")).accepted)
    await coordinator.waitForIdle()
    XCTAssertEqual(events, ["refresh", "outcome"])
    let projection = try XCTUnwrap(
      coordinator.projection(for: GitRepositoryID(root: "/tmp/remote-a")))
    XCTAssertEqual(projection.lastInlineAction, .fetch(try GitRemoteName("origin")))
    XCTAssertEqual(projection.lastInlineDiagnosticCode, "git_remote_succeeded")
    XCTAssertEqual(projection.lastInlineDiagnosticMessage, "Completed.")
  }

  func testTerminationCancelsOwnedWorkAndClearsTransientProjection() async throws {
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        do { try await Task.sleep(for: .seconds(10)) } catch {}
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .cancelled,
          diagnosticCode: "git_remote_cancelled", diagnosticMessage: "Cancelled.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 }, refresh: { _, _ in .acceptedUnchanged })
    let repositoryID = GitRepositoryID(root: "/tmp/remote-a")
    XCTAssertTrue(coordinator.start(Self.request(root: repositoryID.root)).accepted)

    await coordinator.terminate()

    XCTAssertNil(coordinator.projection(for: repositoryID))
    XCTAssertFalse(coordinator.start(Self.request(root: repositoryID.root)).accepted)
  }

  func testUnresolvedPushBlocksRepositoryUntilAcceptedFetchOfExactRemote() async throws {
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        let outcome: GitRemoteSyncOutcome = action == .push ? .unresolved : .succeeded
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: outcome,
          diagnosticCode: "git_remote_result", diagnosticMessage: "Result.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 }, refresh: { _, _ in .acceptedUnchanged })
    let repositoryID = GitRepositoryID(root: "/tmp/remote-a")

    XCTAssertTrue(
      coordinator.start(Self.request(root: repositoryID.root, action: .push)).accepted)
    await coordinator.waitForIdle()
    XCTAssertEqual(
      coordinator.projection(for: repositoryID)?.unresolvedBlock?.remoteName,
      try GitRemoteName("origin"))
    XCTAssertTrue(
      coordinator.start(
        Self.request(
          root: repositoryID.root,
          action: .fetch(try GitRemoteName("backup"))
        )
      ).accepted)
    await coordinator.waitForIdle()
    XCTAssertNotNil(coordinator.projection(for: repositoryID)?.unresolvedBlock)
    XCTAssertTrue(
      coordinator.start(
        Self.request(
          root: repositoryID.root,
          action: .fetch(try GitRemoteName("origin"))
        )
      ).accepted)
    await coordinator.waitForIdle()
    XCTAssertNil(coordinator.projection(for: repositoryID)?.unresolvedBlock)
  }

  func testRecordsOnePrivateActivityLifecycleAndRequiredFetchTracePhases() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let lines = TraceTestLineSink()
    let recorder = GitRemoteSyncActivityRecorder(
      store: store, traceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue))
    let request = Self.request(root: "/private/repository-name")
    let runner = TraceBlockedRemoteSyncRunner()
    let service = GitRemoteSyncService(
      commandRunner: runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: TraceFixedRemoteSyncAuthority(authority: request.authority),
      contextGeneration: { _ in 1 })
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      service: service, currentGeneration: { _ in 1 },
      refresh: { _, _ in .acceptedUnchanged }, activityRecorder: recorder)

    XCTAssertTrue(coordinator.start(request).accepted)
    await runner.waitUntilStarted()
    XCTAssertTrue(lines.lines.contains { $0.contains("git.remote.command_started") })
    XCTAssertFalse(lines.lines.contains { $0.contains("git.remote.command_completed") })
    try await Task.sleep(for: .milliseconds(30))
    await runner.release()
    await coordinator.waitForIdle()

    let records = try lines.lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    let command = try XCTUnwrap(
      records.first { $0["name"] as? String == "git.remote.command_completed" })
    XCTAssertGreaterThan(try XCTUnwrap(command["durationMs"] as? Double), 25)
    let operation = try XCTUnwrap(
      records.first { $0["name"] as? String == "git.remote.operation_completed" })
    let attributes = try XCTUnwrap(operation["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["outcome"] as? String, "succeeded")
    XCTAssertEqual(attributes["command.start_disposition"] as? String, "started")
    let operationIDs = Set(
      records.compactMap { ($0["attributes"] as? [String: Any])?["operation.id"] as? String })
    XCTAssertEqual(operationIDs.count, 1)

    let events = try store.recent(limit: 10, filter: ActivityEventFilter(category: .git))
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.draft.status, .succeeded)
    XCTAssertEqual(events.first?.draft.summary, "Git fetch: completed.")
    XCTAssertEqual(events.first?.draft.context.repoPath, request.authority.repositoryID.root)
    XCTAssertEqual(events.first?.draft.context.workspaceTabID, request.workspaceTabID)
    XCTAssertEqual(events.first?.draft.context.paneID, request.sourcePaneContentID)
    let trace = lines.lines.joined(separator: "\n")
    for phase in [
      "git.remote.requested", "git.remote.preflight_started",
      "git.remote.command_started", "git.remote.command_completed",
      "git.remote.refresh_requested",
    ] {
      XCTAssertTrue(trace.contains(phase), phase)
    }
    XCTAssertFalse(trace.contains("/private/repository-name"))
    XCTAssertFalse(trace.contains("origin"))
    XCTAssertFalse(trace.contains("example.invalid"))
    XCTAssertFalse(trace.contains("secret"))
  }

  func testFactoryClearsAndReprojectsRepositoryProjectionAtCurrentGeneration() async throws {
    let firstRepository = try makeGitRepository()
    let secondRepository = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepository)
      try? FileManager.default.removeItem(at: secondRepository)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstContext = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let projection = GitRemoteSyncProjection(
      repositoryID: firstContext.repositoryID,
      pending: GitRemoteSyncPendingOperation(
        operationID: GitOperationID("factory-pending"), action: .push),
      lastInlineOutcome: .unresolved,
      unresolvedBlock: GitRemoteSyncUnresolvedBlock(
        repositoryID: firstContext.repositoryID,
        remoteName: try GitRemoteName("origin"), action: .push))
    runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
      repositoryID: firstContext.repositoryID, projection: projection)
    let firstRevision = model.panelPresentationRevision
    let firstTransient = nativeWorkspaceTabGitPanelTransientState(
      tabID: firstContext.workspaceTabID, runtime: runtime)
    XCTAssertEqual(firstTransient.remoteSyncProjection?.contextGeneration, 1)
    XCTAssertEqual(firstTransient.remoteSyncProjection?.projection, projection)
    guard case .unavailable(.busy) = firstTransient.remoteSyncAvailability?.fetch else {
      return XCTFail("Expected runtime-projected busy Fetch availability")
    }
    let firstPanel = GitPanelModel(
      state: .resolved(firstContext), transient: firstTransient)
    XCTAssertEqual(firstPanel.remoteSync?.pendingTitle, "Pushing…")
    XCTAssertEqual(
      firstPanel.remoteSync?.outcomeTitle,
      "The remote result could not be confirmed.")

    try replaceSelectedPane(
      in: runtime, withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: secondRepository.path))
    await runtime.reconcileGitFocusedRepoRuntime()
    let secondContext = try resolvedContext(in: runtime)
    let secondRevision = model.panelPresentationRevision
    XCTAssertEqual(secondContext.contextGeneration, 2)
    let secondTransient = nativeWorkspaceTabGitPanelTransientState(
      tabID: secondContext.workspaceTabID, runtime: runtime)
    XCTAssertNil(secondTransient.remoteSyncProjection)
    XCTAssertNotNil(secondTransient.remoteSyncAvailability)
    XCTAssertNil(
      GitPanelModel(
        state: .resolved(secondContext), transient: secondTransient
      ).remoteSync?.outcomeTitle)
    XCTAssertGreaterThan(secondRevision, firstRevision)

    try replaceSelectedPane(
      in: runtime, withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: firstRepository.path))
    await runtime.reconcileGitFocusedRepoRuntime()
    let returnedContext = try resolvedContext(in: runtime)
    let returnedTransient = nativeWorkspaceTabGitPanelTransientState(
      tabID: returnedContext.workspaceTabID, runtime: runtime)
    XCTAssertEqual(returnedContext.contextGeneration, 3)
    XCTAssertEqual(returnedTransient.remoteSyncProjection?.contextGeneration, 3)
    XCTAssertEqual(returnedTransient.remoteSyncProjection?.projection, projection)
    let returnedPanel = GitPanelModel(
      state: .resolved(returnedContext), transient: returnedTransient)
    XCTAssertEqual(returnedPanel.remoteSync?.pendingTitle, "Pushing…")
    XCTAssertEqual(
      returnedPanel.remoteSync?.outcomeTitle,
      "The remote result could not be confirmed.")
    XCTAssertGreaterThan(model.panelPresentationRevision, secondRevision)
  }

  func testRuntimeActionResolutionRequiresAndPreservesExactPickerRemote() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let evil = try GitRemoteName("-evil")
    let all = try GitRemoteName("--all")
    let local = GitBranchEntry(
      fullRefName: "refs/heads/main", displayName: "main", kind: .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)), isCurrent: true)
    model.replaceStateForTesting(
      .resolved(
        Self.context(
          context,
          snapshot: GitRepositorySnapshot(
            repositoryID: context.repositoryID, displayName: "repo",
            branch: GitBranchSnapshot(currentName: "main"), branches: [local],
            configuredRemoteNames: [all, evil],
            availability: GitRepositoryAvailability(state: .available)))))
    let actionContext = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.fetch"), context: actionContext),
      .rejected(GitRemoteSyncActionHandlers.remoteSelectionRequired()))
    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.fetch", payload: ["remote": .string("-evil")]),
        context: actionContext),
      .accepted(.fetch(evil)))
    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.publish", payload: ["remote": .string("--all")]),
        context: actionContext),
      .accepted(.publish(all)))
  }

  func testFactoryKeepsAttachedPushIdentityAcrossTemporaryAvailability() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let remote = try GitRemoteName("team")
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingRef = "refs/remotes/team/main"
    let branches = [
      GitBranchEntry(
        fullRefName: "refs/heads/main", displayName: "main", kind: .local,
        objectID: objectID, upstreamFullRefName: trackingRef,
        upstreamDisplayName: "team/main", isCurrent: true),
      GitBranchEntry(
        fullRefName: trackingRef, displayName: "main", kind: .remoteTracking,
        objectID: objectID, remoteName: "team"),
    ]
    func snapshot(_ state: GitRepositoryAvailabilityState) -> GitRepositorySnapshot {
      GitRepositorySnapshot(
        repositoryID: context.repositoryID, displayName: "repo",
        branch: GitBranchSnapshot(
          currentName: "main", upstreamName: "team/main", upstreamRemoteName: remote,
          upstreamRemoteFullRef: try! GitFullRef("refs/heads/main"),
          upstreamTrackingFullRef: try! GitFullRef(trackingRef),
          upstreamTrackingObjectID: objectID),
        branches: branches, configuredRemoteNames: [remote],
        availability: GitRepositoryAvailability(state: state))
    }
    model.replaceStateForTesting(
      .resolved(Self.context(context, snapshot: snapshot(.available))))

    runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
      repositoryID: context.repositoryID,
      projection: GitRemoteSyncProjection(
        repositoryID: context.repositoryID,
        pending: GitRemoteSyncPendingOperation(
          operationID: GitOperationID("busy"), action: .push)))
    var transient = nativeWorkspaceTabGitPanelTransientState(
      tabID: context.workspaceTabID, runtime: runtime)
    XCTAssertEqual(transient.remoteSyncHasTrackingAuthority, true)
    guard case .unavailable(.busy) = transient.remoteSyncAvailability?.push else {
      return XCTFail("Expected busy Push availability")
    }
    XCTAssertEqual(
      GitPanelModel(state: .resolved(context), transient: transient)
        .remoteSync?.pushOrPublish.title,
      "Push")

    runtime.gitFocusedRepoRuntimeStore.clearRemoteSyncProjections()
    runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
      repositoryID: context.repositoryID,
      projection: GitRemoteSyncProjection(
        repositoryID: context.repositoryID, lastInlineOutcome: .unresolved,
        unresolvedBlock: GitRemoteSyncUnresolvedBlock(
          repositoryID: context.repositoryID, remoteName: remote, action: .push)))
    transient = nativeWorkspaceTabGitPanelTransientState(
      tabID: context.workspaceTabID, runtime: runtime)
    guard case .unavailable(.unresolvedOutcome) = transient.remoteSyncAvailability?.push else {
      return XCTFail("Expected unresolved Push availability")
    }
    XCTAssertEqual(
      GitPanelModel(state: .resolved(context), transient: transient)
        .remoteSync?.pushOrPublish.title,
      "Push")

    runtime.gitFocusedRepoRuntimeStore.clearRemoteSyncProjections()
    let staleContext = Self.context(context, snapshot: snapshot(.stale))
    model.replaceStateForTesting(.resolved(staleContext))
    transient = nativeWorkspaceTabGitPanelTransientState(
      tabID: context.workspaceTabID, runtime: runtime)
    guard case .unavailable(.staleAuthority) = transient.remoteSyncAvailability?.push else {
      return XCTFail("Expected stale Push availability")
    }
    XCTAssertEqual(transient.remoteSyncHasTrackingAuthority, true)
    XCTAssertEqual(
      GitPanelModel(state: .resolved(staleContext), transient: transient)
        .remoteSync?.pushOrPublish.title,
      "Push")
  }

  func testRuntimeActionResolutionRefusesOnlyOptionLikePull() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let evil = try GitRemoteName("-evil")
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingRef = "refs/remotes/-evil/main"
    let branches = [
      GitBranchEntry(
        fullRefName: "refs/heads/main", displayName: "main", kind: .local,
        objectID: objectID, upstreamFullRefName: trackingRef,
        upstreamDisplayName: "-evil/main", isCurrent: true),
      GitBranchEntry(
        fullRefName: trackingRef, displayName: "-evil/main", kind: .remoteTracking,
        objectID: objectID, remoteName: "-evil"),
    ]
    model.replaceStateForTesting(
      .resolved(
        Self.context(
          context,
          snapshot: GitRepositorySnapshot(
            repositoryID: context.repositoryID, displayName: "repo",
            branch: GitBranchSnapshot(
              currentName: "main", upstreamName: "-evil/main", upstreamRemoteName: evil,
              upstreamRemoteFullRef: try GitFullRef("refs/heads/main"),
              upstreamTrackingFullRef: try GitFullRef(trackingRef),
              upstreamTrackingObjectID: objectID),
            branches: branches, configuredRemoteNames: [evil],
            availability: GitRepositoryAvailability(state: .available)))))
    let actionContext = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.pull"), context: actionContext),
      .rejected(GitRemoteSyncActionHandlers.unavailable(.optionLikePullRemote)))
    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.push"), context: actionContext),
      .accepted(.push))
    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.fetch"), context: actionContext),
      .accepted(.fetch(evil)))
  }

  func testCachedAuthorityUsesExactCustomUpstreamAtomsWithOverlappingRemoteNames() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let team = try GitRemoteName("team")
    let teamOrigin = try GitRemoteName("team/origin")
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingRef = try GitFullRef("refs/cache/truth/release/custom")
    let local = GitBranchEntry(
      fullRefName: "refs/heads/main", displayName: "main", kind: .local,
      objectID: objectID, upstreamFullRefName: trackingRef.rawValue,
      upstreamDisplayName: trackingRef.rawValue, isCurrent: true)
    model.replaceStateForTesting(
      .resolved(
        Self.context(
          context,
          snapshot: GitRepositorySnapshot(
            repositoryID: context.repositoryID, displayName: "repo",
            branch: GitBranchSnapshot(
              currentName: "main", upstreamName: trackingRef.rawValue,
              upstreamRemoteName: teamOrigin,
              upstreamRemoteFullRef: try GitFullRef("refs/heads/release/custom"),
              upstreamTrackingFullRef: trackingRef,
              upstreamTrackingObjectID: objectID),
            branches: [local], configuredRemoteNames: [team, teamOrigin],
            availability: GitRepositoryAvailability(state: .available)))))
    let actionContext = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.pull"), context: actionContext),
      .accepted(.pull))
    XCTAssertEqual(
      runtime.gitRuntimeCoordinator.resolveRemoteSyncAction(
        ActionRequest(id: "git.push"), context: actionContext),
      .accepted(.push))

    model.replaceStateForTesting(
      .resolved(
        Self.context(
          context,
          snapshot: GitRepositorySnapshot(
            repositoryID: context.repositoryID, displayName: "repo",
            branch: GitBranchSnapshot(
              currentName: "main", upstreamName: trackingRef.rawValue,
              upstreamRemoteName: teamOrigin,
              upstreamRemoteFullRef: try GitFullRef("refs/heads/release/custom"),
              upstreamTrackingFullRef: trackingRef),
            branches: [local], configuredRemoteNames: [team, teamOrigin],
            availability: GitRepositoryAvailability(state: .available)))))
    let missingTrackingAvailability = try XCTUnwrap(
      runtime.gitRuntimeCoordinator.remoteSyncAvailability(for: model))

    XCTAssertEqual(
      missingTrackingAvailability.fetch,
      .available(.fetch(teamOrigin)))
    XCTAssertEqual(missingTrackingAvailability.pull, .unavailable(.missingUpstreamTrackingRef))
    XCTAssertEqual(missingTrackingAvailability.push, .unavailable(.missingUpstreamTrackingRef))
  }

  private static func context(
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

  private static func request(
    root: String, generation: Int = 1,
    action: GitRemoteSyncAction = .fetch(try! GitRemoteName("origin"))
  )
    -> GitRemoteSyncWorkflowRequest
  {
    let repositoryID = GitRepositoryID(root: root)
    return GitRemoteSyncWorkflowRequest(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      authority: GitRemoteSyncAuthority(
        repositoryID: repositoryID, contextGeneration: generation,
        localFullRef: try! GitFullRef("refs/heads/main"),
        localObjectID: try! GitObjectID(String(repeating: "a", count: 40)),
        configuredRemoteNames: [try! GitRemoteName("origin"), try! GitRemoteName("backup")],
        upstream: GitRemoteSyncUpstream(
          remoteName: try! GitRemoteName("origin"),
          remoteFullRef: try! GitFullRef("refs/heads/main"),
          remoteTrackingFullRef: try! GitFullRef("refs/remotes/origin/main"),
          remoteTrackingObjectID: try! GitObjectID(String(repeating: "b", count: 40))),
        preCommandRemoteObservation: nil),
      action: action)
  }

}

private actor GitRemoteSyncExecutionProbe {
  private var active = 0
  private var maximum = 0
  private var total = 0

  func begin(_ repositoryID: GitRepositoryID) {
    _ = repositoryID
    active += 1
    total += 1
    maximum = max(maximum, active)
  }

  func end(_ repositoryID: GitRepositoryID) {
    _ = repositoryID
    active -= 1
  }

  func executionCount() -> Int { total }
  func maximumConcurrentCount() -> Int { maximum }
}

extension GitRemoteSyncServiceResult {
  fileprivate static let stale = GitRemoteSyncServiceResult(
    commandStartDisposition: .notStarted, outcome: .stale,
    diagnosticCode: "git_remote_stale", diagnosticMessage: "Stale.",
    localRefreshEffect: nil)
}

private struct TraceFixedRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring {
  let authority: GitRemoteSyncAuthority

  func acquire(
    repoRoot: String, contextGeneration: Int, requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority { authority }
}

private actor TraceBlockedRemoteSyncRunner: GitCommandRunning {
  private var started = false
  private var startWaiter: CheckedContinuation<Void, Never>?
  private var releaseWaiter: CheckedContinuation<Void, Never>?

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    onStart()
    started = true
    startWaiter?.resume()
    startWaiter = nil
    await withCheckedContinuation { releaseWaiter = $0 }
    return .succeeded(stdout: Data(), stderr: Data("https://user:secret@example.invalid".utf8))
  }

  func waitUntilStarted() async {
    guard !started else { return }
    await withCheckedContinuation { startWaiter = $0 }
  }

  func release() {
    releaseWaiter?.resume()
    releaseWaiter = nil
  }
}
