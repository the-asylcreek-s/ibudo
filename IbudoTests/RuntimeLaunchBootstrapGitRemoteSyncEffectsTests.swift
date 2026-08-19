import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncEffectsTests: XCTestCase {
  func testAcceptedRefreshTruthDrivesExactGitHubEffectMatrix() async throws {
    let origin = try GitRemoteName("origin")
    let cases:
      [(GitRemoteSyncAction, GitRemoteSyncOutcome, Bool, GitRemoteSyncGitHubRefreshEffect?)] = [
        (.fetch(origin), .succeeded, false, .currentBranchPullRequest),
        (.pull, .succeeded, false, nil),
        (.pull, .succeeded, true, .currentBranchAndLists),
        (.push, .succeeded, false, .currentBranchAndLists),
        (.publish(origin), .succeeded, false, .currentBranchAndLists),
        (.fetch(origin), .authenticationRequired, false, nil),
      ]

    for (index, item) in cases.enumerated() {
      var callbacks: [GitRemoteSyncGitHubRefreshEffect] = []
      let coordinator = GitRemoteSyncWorkflowCoordinator(
        execute: { action, _, _, _ in
          GitRemoteSyncServiceResult(
            commandStartDisposition: .started, outcome: item.1,
            diagnosticCode: "matrix", diagnosticMessage: "Matrix.",
            localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
        },
        currentGeneration: { _ in 1 },
        refresh: { _, _ in
          GitRemoteSyncRefreshAcceptance(accepted: true, localHeadChanged: item.2)
        },
        refreshGitHub: { _, effect in callbacks.append(effect) })

      XCTAssertTrue(
        coordinator.start(Self.request(root: "/tmp/github-matrix-\(index)", action: item.0))
          .accepted)
      await coordinator.waitForIdle()
      XCTAssertEqual(callbacks, item.3.map { [$0] } ?? [], "case \(index)")
    }
  }

  func testProvenPushSuccessPreservesRemoteOutcomeWhenLocalRefreshIsRejected() async throws {
    var callbacks: [GitRemoteSyncGitHubRefreshEffect] = []
    let root = "/tmp/push-refresh-rejected"
    let store = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let recorder = GitRemoteSyncActivityRecorder(
      store: store, traceRecorder: RuntimeTraceRecorder(lineSink: { _ in }))
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_push_applied", diagnosticMessage: "Applied.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 },
      refresh: { _, _ in
        GitRemoteSyncRefreshAcceptance(accepted: false, localHeadChanged: false)
      }, refreshGitHub: { _, effect in callbacks.append(effect) },
      activityRecorder: recorder)

    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .push)).accepted)
    await coordinator.waitForIdle()

    let projection = try XCTUnwrap(coordinator.projection(for: GitRepositoryID(root: root)))
    XCTAssertEqual(projection.lastInlineOutcome, .needsUserAction)
    XCTAssertNil(projection.unresolvedBlock)
    XCTAssertTrue(callbacks.isEmpty)
    XCTAssertEqual(
      projection.lastInlineDiagnosticCode, "git_remote_refresh_reconciliation_failed")
    XCTAssertEqual(
      projection.lastInlineDiagnosticMessage,
      "Remote operation succeeded, but refreshed local truth was not accepted.")
    let activity = try XCTUnwrap(
      store.recent(limit: 1, filter: ActivityEventFilter(category: .git)).first)
    XCTAssertEqual(activity.draft.status, .blocked)
    XCTAssertEqual(activity.draft.severity, .warning)
    XCTAssertEqual(activity.draft.eventType, "git.remote.refresh_reconciliation_failed")
    XCTAssertEqual(
      activity.draft.summary,
      "Remote operation succeeded, but refreshed local truth requires attention.")
    XCTAssertEqual(activity.draft.diagnosticCode, "git_remote_refresh_reconciliation_failed")
    XCTAssertEqual(activity.draft.metadata["outcome"], .string("succeeded"))
  }

  func testEveryStartedOutcomeRefreshesExactTruthWhilePreNetworkStaleDoesNot() async throws {
    let origin = try GitRemoteName("origin")
    let cases: [(GitRemoteSyncAction, GitRemoteSyncOutcome)] = [
      (.fetch(origin), .authenticationRequired),
      (.pull, .cancelled),
      (.push, .timedOut),
      (.push, .unresolved),
      (.publish(origin), .stale),
    ]

    for (index, item) in cases.enumerated() {
      var refreshEffects: [GitRemoteSyncLocalRefreshEffect] = []
      let coordinator = GitRemoteSyncWorkflowCoordinator(
        execute: { action, _, _, _ in
          GitRemoteSyncServiceResult(
            commandStartDisposition: .started, outcome: item.1,
            diagnosticCode: "matrix", diagnosticMessage: "Matrix.",
            localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
        }, currentGeneration: { _ in 1 },
        refresh: { _, effect in
          refreshEffects.append(effect)
          return GitRemoteSyncRefreshAcceptance(accepted: true, localHeadChanged: false)
        })
      XCTAssertTrue(
        coordinator.start(Self.request(root: "/tmp/refresh-matrix-\(index)", action: item.0))
          .accepted)
      await coordinator.waitForIdle()
      XCTAssertEqual(
        refreshEffects, [GitRemoteSyncPolicy.localRefreshEffect(afterStarting: item.0)])
    }

    var staleRefreshCount = 0
    let stale = GitRemoteSyncWorkflowCoordinator(
      execute: { _, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .notStarted, outcome: .stale,
          diagnosticCode: "stale", diagnosticMessage: "Stale.", localRefreshEffect: nil)
      }, currentGeneration: { _ in 1 },
      refresh: { _, _ in
        staleRefreshCount += 1
        return GitRemoteSyncRefreshAcceptance(accepted: true, localHeadChanged: false)
      })
    XCTAssertTrue(stale.start(Self.request(root: "/tmp/pre-network-stale")).accepted)
    await stale.waitForIdle()
    XCTAssertEqual(staleRefreshCount, 0)
  }

  func testUnresolvedBlockAllowsPullAndFetchButRejectsPushAndPublish() async throws {
    let origin = try GitRemoteName("origin")
    let backup = try GitRemoteName("backup")
    let fetchOutcome = GitRemoteSyncOutcomeProbe(.succeeded)
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        let outcome: GitRemoteSyncOutcome
        switch action {
        case .push: outcome = .unresolved
        case .fetch: outcome = await fetchOutcome.value()
        case .pull, .publish: outcome = .succeeded
        }
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: outcome,
          diagnosticCode: "block", diagnosticMessage: "Block.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 },
      refresh: { _, _ in GitRemoteSyncRefreshAcceptance(accepted: true, localHeadChanged: false) })
    let root = "/tmp/unresolved-admission"

    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .push)).accepted)
    await coordinator.waitForIdle()
    XCTAssertEqual(
      coordinator.projection(for: GitRepositoryID(root: root))?.lastInlineOutcome, .unresolved)
    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .pull)).accepted)
    await coordinator.waitForIdle()
    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .fetch(backup))).accepted)
    await coordinator.waitForIdle()
    XCTAssertNotNil(coordinator.projection(for: GitRepositoryID(root: root))?.unresolvedBlock)
    XCTAssertFalse(coordinator.start(Self.request(root: root, action: .push)).accepted)
    XCTAssertFalse(coordinator.start(Self.request(root: root, action: .publish(origin))).accepted)

    await fetchOutcome.set(.authenticationRequired)
    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .fetch(origin))).accepted)
    await coordinator.waitForIdle()
    XCTAssertNotNil(coordinator.projection(for: GitRepositoryID(root: root))?.unresolvedBlock)
    await fetchOutcome.set(.stale)
    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .fetch(origin))).accepted)
    await coordinator.waitForIdle()
    XCTAssertNotNil(coordinator.projection(for: GitRepositoryID(root: root))?.unresolvedBlock)
    await fetchOutcome.set(.succeeded)
    XCTAssertTrue(coordinator.start(Self.request(root: root, action: .fetch(origin))).accepted)
    await coordinator.waitForIdle()
    XCTAssertNil(coordinator.projection(for: GitRepositoryID(root: root))?.unresolvedBlock)
  }

  func testPanelLifecycleWithoutUserOperationDoesNotEmitGitHubCallback() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    var callbackCount = 0
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { _, _, _, _ in
        XCTFail("Panel lifecycle must not start remote work")
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .notStarted, outcome: .stale,
          diagnosticCode: "unexpected", diagnosticMessage: "Unexpected.",
          localRefreshEffect: nil)
      }, currentGeneration: { _ in nil }, refresh: { _, _ in .acceptedUnchanged },
      refreshGitHub: { _, _ in callbackCount += 1 })

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext())
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext())
    await coordinator.waitForIdle()

    XCTAssertEqual(callbackCount, 0)
  }

  func testRetargetClearsOldRepositoryProjectionBeforeResolutionCompletes() async throws {
    let firstRepository = try makeGitRepository()
    let secondRepository = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepository)
      try? FileManager.default.removeItem(at: secondRepository)
    }
    let resolver = GitRemoteSyncResolverGate(suspendedPath: secondRepository.path)
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepository.path,
      gitFocusedRepoResolver: { path, _ in await resolver.resolve(path) })
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstContext = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
      repositoryID: firstContext.repositoryID,
      projection: GitRemoteSyncProjection(
        repositoryID: firstContext.repositoryID, lastInlineOutcome: .succeeded))
    XCTAssertNotNil(model.remoteSyncProjection)
    let projectedRevision = model.panelPresentationRevision

    try replaceSelectedPane(
      in: runtime, withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: secondRepository.path))
    let retarget = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    await resolver.waitUntilSuspended()
    XCTAssertTrue(model.isRetargeting)
    XCTAssertNil(model.remoteSyncProjection)
    XCTAssertGreaterThan(model.panelPresentationRevision, projectedRevision)
    runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
      repositoryID: firstContext.repositoryID,
      projection: GitRemoteSyncProjection(
        repositoryID: firstContext.repositoryID, lastInlineOutcome: .unresolved))

    XCTAssertNil(model.remoteSyncProjection)
    await resolver.resume()
    await retarget.value
    XCTAssertNil(model.remoteSyncProjection)
  }

  func testReconciliationTracesRequireServiceEvidenceAndPreservePhaseOrder() async throws {
    let lines = TraceTestLineSink()
    let recorder = GitRemoteSyncActivityRecorder(
      store: ActivityEventStore(database: try StorageTestFixture.migratedDatabase()),
      traceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue))
    let withoutEvidence = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .notApplied(.rejected),
          diagnosticCode: "git_remote_push_destination_absent",
          diagnosticMessage: "Absent.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      }, currentGeneration: { _ in 1 }, refresh: { _, _ in .acceptedUnchanged },
      activityRecorder: recorder)
    XCTAssertTrue(
      withoutEvidence.start(Self.request(root: "/tmp/no-reconciliation", action: .push)).accepted)
    await withoutEvidence.waitForIdle()
    let absentTrace = lines.lines.joined(separator: "\n")
    XCTAssertFalse(absentTrace.contains("git.remote.reconciliation_started"))
    XCTAssertFalse(absentTrace.contains("git.remote.reconciliation_completed"))

    let orderedLines = TraceTestLineSink()
    let orderedRecorder = GitRemoteSyncActivityRecorder(
      store: ActivityEventStore(database: try StorageTestFixture.migratedDatabase()),
      traceRecorder: RuntimeTraceRecorder(lineSink: orderedLines.enqueue))
    let withEvidence = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_push_applied", diagnosticMessage: "Applied.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action),
          reconciliationEvidence: .completed)
      }, currentGeneration: { _ in 1 }, refresh: { _, _ in .acceptedUnchanged },
      activityRecorder: orderedRecorder)
    XCTAssertTrue(
      withEvidence.start(Self.request(root: "/tmp/with-reconciliation", action: .push)).accepted)
    await withEvidence.waitForIdle()
    let trace = orderedLines.lines.joined(separator: "\n")
    let commandStarted = try XCTUnwrap(trace.range(of: "git.remote.command_started"))
    let reconciliationStarted = try XCTUnwrap(
      trace.range(of: "git.remote.reconciliation_started"))
    let reconciliationCompleted = try XCTUnwrap(
      trace.range(of: "git.remote.reconciliation_completed"))
    let commandCompleted = try XCTUnwrap(trace.range(of: "git.remote.command_completed"))
    XCTAssertLessThan(commandStarted.lowerBound, commandCompleted.lowerBound)
    XCTAssertLessThan(commandCompleted.lowerBound, reconciliationStarted.lowerBound)
    XCTAssertLessThan(reconciliationStarted.lowerBound, reconciliationCompleted.lowerBound)
  }

  func testPanelCloseAndRetargetDoNotCancelRepositoryOwnedWork() async throws {
    let firstRepository = try makeGitRepository()
    let secondRepository = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepository)
      try? FileManager.default.removeItem(at: secondRepository)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepository.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstContext = try resolvedContext(in: runtime)
    let gate = GitRemoteSyncExecutionGate()
    let coordinator = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        await gate.suspend()
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "completed", diagnosticMessage: "Completed.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      },
      currentGeneration: { repositoryID in
        guard
          let context = runtime.gitFocusedRepoRuntimeStore.model(
            for: runtime.workspaceTabStore.selectedTabID)?.state.resolvedContext,
          context.repositoryID == repositoryID
        else { return nil }
        return context.contextGeneration
      },
      refresh: { _, _ in .acceptedUnchanged },
      projectionChanged: { repositoryID, projection in
        runtime.gitFocusedRepoRuntimeStore.publishRemoteSync(
          repositoryID: repositoryID, projection: projection)
      })

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext())
    XCTAssertTrue(
      coordinator.start(Self.request(root: firstContext.repositoryID.root)).accepted)
    await gate.waitUntilSuspended()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext())
    try replaceSelectedPane(
      in: runtime, withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: secondRepository.path))
    await runtime.reconcileGitFocusedRepoRuntime()
    let secondContext = try resolvedContext(in: runtime)
    XCTAssertNil(
      nativeWorkspaceTabGitPanelTransientState(
        tabID: secondContext.workspaceTabID, runtime: runtime
      ).remoteSyncProjection)

    await gate.resume()
    await coordinator.waitForIdle()
    XCTAssertNil(
      nativeWorkspaceTabGitPanelTransientState(
        tabID: secondContext.workspaceTabID, runtime: runtime
      ).remoteSyncProjection)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.currentRemoteSyncProjection(
        repositoryID: firstContext.repositoryID)?.lastInlineOutcome,
      .succeeded)

    try replaceSelectedPane(
      in: runtime, withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: firstRepository.path))
    await runtime.reconcileGitFocusedRepoRuntime()
    let returnedContext = try resolvedContext(in: runtime)
    let returned = nativeWorkspaceTabGitPanelTransientState(
      tabID: returnedContext.workspaceTabID, runtime: runtime
    ).remoteSyncProjection
    XCTAssertEqual(returnedContext.contextGeneration, 3)
    XCTAssertEqual(returned?.contextGeneration, 3)
    XCTAssertEqual(returned?.projection.lastInlineOutcome, .succeeded)
  }

  private static func request(
    root: String,
    action: GitRemoteSyncAction = .fetch(try! GitRemoteName("origin"))
  ) -> GitRemoteSyncWorkflowRequest {
    let repositoryID = GitRepositoryID(root: root)
    return GitRemoteSyncWorkflowRequest(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      authority: GitRemoteSyncAuthority(
        repositoryID: repositoryID, contextGeneration: 1,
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

private actor GitRemoteSyncOutcomeProbe {
  private var outcome: GitRemoteSyncOutcome

  init(_ outcome: GitRemoteSyncOutcome) {
    self.outcome = outcome
  }

  func value() -> GitRemoteSyncOutcome { outcome }
  func set(_ outcome: GitRemoteSyncOutcome) { self.outcome = outcome }
}

private actor GitRemoteSyncExecutionGate {
  private var suspended = false
  private var continuation: CheckedContinuation<Void, Never>?

  func suspend() async {
    suspended = true
    await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

private actor GitRemoteSyncResolverGate {
  private let suspendedPath: String
  private var suspended = false
  private var continuation: CheckedContinuation<Void, Never>?

  init(suspendedPath: String) {
    self.suspendedPath = suspendedPath
  }

  func resolve(_ path: String) async -> GitRepositoryResolution {
    if path == suspendedPath {
      suspended = true
      await withCheckedContinuation { continuation = $0 }
    }
    return .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}
