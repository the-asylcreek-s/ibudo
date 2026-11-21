import AppKit
import Foundation
import GRDB
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
@testable import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapGitHubTests {
  func testProductionCreatePresentationOpensBeforeRefreshAndSelectsOnlyRemote() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionModalTerminationRunner()
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let actionContext = Self.actionContext(context)
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    originWindow.isReleasedWhenClosed = false
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    _ = originWindow.makeFirstResponder(originResponder)
    AppShellRouteContextProvider.registerActionContext(for: originWindow) { actionContext }
    defer { originWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: nil)
    let remote = GitHubCreateRemoteObservation(
      remoteName: "team", repositoryID: repositoryID,
      remoteTrackingFullRef: "refs/remotes/team/main", objectID: nil)
    let input = try GitHubCreatePolicyInput(
      localRepositoryID: prepared.binding.localRepositoryID,
      contextGeneration: prepared.binding.contextGeneration,
      localFullRef: prepared.query.localFullRef,
      localHeadObjectID: prepared.query.localHeadObjectID,
      baseRepositoryID: repositoryID, baseRefName: "main",
      headRepositoryID: repositoryID, headFullRef: prepared.query.head.fullRef,
      existingPullRequest: false, upstream: nil, selectedRemote: remote)
    let liveHead = try GitHubCreateHeadObservation(
      repositoryID: repositoryID, fullRef: prepared.query.head.fullRef,
      objectID: nil, ownerKind: .user, ownerLogin: "owner")
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: prepared.binding, currentQuery: nil,
      pullRequest: nil,
      createCapability: .requiresPublishedHeadSelection(
        localFullRef: prepared.query.localFullRef,
        localHeadObjectID: prepared.query.localHeadObjectID),
      metadata: try GitHubRepositoryMetadata(
        repositoryID: repositoryID,
        url: URL(string: "https://github.com/owner/repository")!,
        defaultBranch: "main"),
      workspaceTabID: prepared.context.workspaceTabID,
      localFullRef: prepared.query.localFullRef,
      localHeadObjectID: prepared.query.localHeadObjectID,
      publishedUpstream: nil,
      createPresentationOptions: [
        "team": .init(input: input, liveHead: liveHead)
      ])
    let gitRunner = GitHubPresentationRefreshGitRunner(
      fullRef: prepared.query.localFullRef,
      objectID: prepared.query.localHeadObjectID)
    let production = GitHubProductionWorkflowCoordinator(
      executor: runner, gitRunner: gitRunner,
      operationQueue: runtime.gitOperationQueue,
      operationCoordinator: runtime.gitHubOperationCoordinator,
      runCleanup: runtime.gitHubRunCleanup,
      focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      runtimeProvider: { runtime })
    let runtimeModel = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
    runtimeModel.branchPaletteValue = GitBranchPaletteValue(
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      repositoryID: context.repositoryID,
      repoRoot: context.repositoryID.root,
      contextGeneration: context.contextGeneration,
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/topic", displayName: "topic", kind: .local,
          objectID: prepared.query.localHeadObjectID, isCurrent: true),
        GitBranchEntry(
          fullRefName: "refs/remotes/team/main", displayName: "main",
          kind: .remoteTracking,
          objectID: try GitObjectID(String(repeating: "a", count: 40)),
          remoteName: "team"),
      ],
      acceptedBranchValueAt: Date())
    let githubBaseline = await runner.requestCount()

    XCTAssertEqual(
      production.openCreate(
        .init(
          targetID: prepared.targetID, authority: authority,
          context: actionContext)),
      .succeeded)
    while production.modalCoordinator.windowForTesting == nil { await Task.yield() }
    XCTAssertEqual(
      production.modalCoordinator.createStateForTesting?.headBranches.map(\.fullRefName),
      ["refs/heads/topic", "refs/remotes/team/main"])
    XCTAssertEqual(
      production.modalCoordinator.createStateForTesting?.baseBranches.map(\.fullRefName),
      ["refs/remotes/team/main"])
    XCTAssertEqual(production.modalCoordinator.createStateForTesting?.remoteName, "team")
    XCTAssertFalse(production.modalCoordinator.createStateForTesting?.showsRemotePicker == true)
    XCTAssertEqual(
      production.modalCoordinator.createStateForTesting?.presentation.remoteNames, ["team"])
    XCTAssertEqual(production.modalCoordinator.createStateForTesting?.title, "Feature title")
    XCTAssertEqual(production.modalCoordinator.createStateForTesting?.body, "Detailed body")
    production.modalCoordinator.createStateForTesting?.title = "Exact title"
    production.modalCoordinator.createFormDidChange()
    await gitRunner.resumeRefresh()
    while production.modalCoordinator.createStateForTesting?.submitTitle != "Create PR" {
      await Task.yield()
    }

    XCTAssertTrue(production.modalCoordinator.createStateForTesting?.canSubmit == true)
    let githubAfterRefresh = await runner.requestCount()
    let gitAfterRefresh = await gitRunner.requestCount()
    XCTAssertGreaterThan(githubAfterRefresh, githubBaseline)
    XCTAssertGreaterThan(gitAfterRefresh, 1)
    production.modalCoordinator.createStateForTesting?.title = "Updated title"
    production.modalCoordinator.createFormDidChange()
    for _ in 0..<20 { await Task.yield() }
    let githubAfterTyping = await runner.requestCount()
    let gitAfterTyping = await gitRunner.requestCount()
    XCTAssertEqual(githubAfterTyping, githubAfterRefresh)
    XCTAssertEqual(gitAfterTyping, gitAfterRefresh)
    production.modalCoordinator.cancelForTesting()
    while !production.presentationTasks.isEmpty { await Task.yield() }
  }

  func testProductionCleanCheckoutCancelsDuringTermination() async throws {
    let fixture = try await productionCheckoutTerminationFixture(workingTreeDirty: false)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let checkout = Task { @MainActor in
      await fixture.runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
        targetID: fixture.targetID, confirmation: .none,
        context: Self.actionContext(fixture.context))
    }
    let checkoutStarted = await fixture.runner.waitUntilCheckoutStarted()
    XCTAssertTrue(checkoutStarted, "Checkout did not start before termination")

    let terminated = await fixture.runtime.applicationWillTerminate().value
    _ = await checkout.value
    let checkoutCancelled = await fixture.runner.checkoutWasCancelled()

    XCTAssertTrue(terminated)
    XCTAssertTrue(checkoutCancelled)
  }

  func testProductionConfirmedDirtyCheckoutModalCancelsDuringTermination() async throws {
    let fixture = try await productionCheckoutTerminationFixture(workingTreeDirty: true)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let presentation = GitHubWorkflowCoordinator.WorkflowPresentationInvocation(
      targetID: fixture.targetID, authority: fixture.authority)
    let preparedCheckout = await fixture.production.prepareCheckout(presentation)
    let authorization = try XCTUnwrap(preparedCheckout)
    XCTAssertNotNil(authorization.confirmationID)
    let checkout = Task { @MainActor in
      await GitHubProductionWorkflowCoordinator.$currentModalSubmissionID.withValue(UUID()) {
        await fixture.production.checkout(
          GitHubWorkflowCoordinator.WorkflowMutationInvocation(
            targetID: fixture.targetID, authority: fixture.authority,
            formID: nil, confirmationID: nil,
            authorization: .checkout(authorization), operationID: "dirty-checkout",
            publishOperationState: {}))
      }
    }
    let checkoutStarted = await fixture.runner.waitUntilCheckoutStarted()
    XCTAssertTrue(checkoutStarted, "Checkout did not start before termination")

    let terminated = await fixture.runtime.applicationWillTerminate().value
    _ = await checkout.value
    let checkoutCancelled = await fixture.runner.checkoutWasCancelled()

    XCTAssertTrue(terminated)
    XCTAssertTrue(checkoutCancelled)
    XCTAssertTrue(fixture.production.modalMutationOperationIDs.isEmpty)
  }

  func testTerminationReevaluatesCheckoutSubmissionClassificationBeforeCancellation()
    async throws
  {
    let fixture = try await productionCheckoutTerminationFixture(workingTreeDirty: true)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let presentation = GitHubWorkflowCoordinator.WorkflowPresentationInvocation(
      targetID: fixture.targetID, authority: fixture.authority)
    let preparedCheckout = await fixture.production.prepareCheckout(presentation)
    let authorization = try XCTUnwrap(preparedCheckout)
    let gate = GitHubModalMutationStartGate()
    fixture.production.scheduleModalSubmission {
      _ = await fixture.production.checkout(
        GitHubWorkflowCoordinator.WorkflowMutationInvocation(
          targetID: fixture.targetID, authority: fixture.authority,
          formID: nil, confirmationID: nil,
          authorization: .checkout(authorization), operationID: "dirty-checkout-race",
          publishOperationState: { await gate.enterAndWait() }))
    }
    await gate.waitUntilEntered()

    let termination = fixture.runtime.applicationWillTerminate()
    await Task.yield()
    await gate.open()

    let terminated = await termination.value
    if !terminated {
      fixture.production.cancelActiveMutations()
    }
    let checkoutStopped = await fixture.runner.checkoutStoppedOrNotStarted()
    XCTAssertTrue(terminated)
    XCTAssertTrue(checkoutStopped)
    XCTAssertTrue(fixture.production.modalMutationOperationIDs.isEmpty)
  }

  func testProductionMergePresentationCannotReopenAfterTermination() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionModalTerminationRunner()
    let gate = GitHubModalMutationStartGate()
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner,
      lifecycleTestSeam: .init(beforeMergePresentation: { await gate.enterAndWait() }))
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repositoryID, number: 12),
      title: "Pull request", state: .open, isDraft: false,
      baseRefName: "main", headRefName: "feature",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repositoryID, crossRepository: .no,
      mergeability: .mergeable, mergeState: .clean,
      url: URL(string: "https://github.com/owner/repository/pull/12")!,
      updatedAt: ISO8601DateFormatter().date(from: "2026-08-01T00:00:00Z")!)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: summary)
    let repository = await runtime.gitHubRepositoryStore.model(
      for: prepared.context.repositoryID)
    let selectedList = try XCTUnwrap(repository?.selectedList)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, selection: selectedList,
      generation: prepared.context.contextGeneration)
    let capturedListToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let listToken = try XCTUnwrap(capturedListToken)
    let listAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [summary], for: listToken, source: .runtime)
    XCTAssertTrue(listAccepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
    runtime.gitHubWorkflowCoordinator.mergeAuthorities[prepared.context.repositoryID, default: [:]][
      summary.id] =
      try GitHubPullRequestMergeAuthority(
        repositoryID: repositoryID, pullRequestNumber: summary.id.number,
        baseRefName: summary.baseRefName,
        mode: .ordinary(
          allowedMethods: [.mergeCommit, .squash, .rebase],
          defaultMethod: .mergeCommit))
    let presentationRequestBaseline = await runner.requestCount()
    let targetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.pullRequestTargetIDs[summary.id])

    let result = await runtime.gitHubWorkflowCoordinator.openMergePullRequest(
      targetID: targetID, context: Self.actionContext(context))
    XCTAssertEqual(result, .succeeded)
    await gate.waitUntilEntered()
    let presentationRequestCount = await runner.requestCount()
    XCTAssertEqual(presentationRequestCount, presentationRequestBaseline)
    let presentationTask = try XCTUnwrap(
      runtime.gitHubProductionWorkflowCoordinator.presentationTasks.values.first)

    let shouldTerminate = await runtime.applicationWillTerminate().value
    XCTAssertTrue(shouldTerminate)
    await gate.open()
    await presentationTask.value

    XCTAssertTrue(runtime.gitHubProductionWorkflowCoordinator.mergeSessions.isEmpty)
    XCTAssertNil(runtime.gitHubProductionWorkflowCoordinator.modalCoordinator.windowForTesting)
  }

  func testProductionMergePresentationResolvesAuthorityOnDemand() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = GitHubModalMutationStartGate()
    let runner = GitHubProductionModalTerminationRunner(mergeAuthorityGate: gate)
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let actionContext = Self.actionContext(context)
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
      backing: .buffered, defer: false)
    originWindow.isReleasedWhenClosed = false
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    _ = originWindow.makeFirstResponder(originResponder)
    AppShellRouteContextProvider.registerActionContext(for: originWindow) { actionContext }
    defer { originWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: summary)
    let repository = await runtime.gitHubRepositoryStore.model(
      for: prepared.context.repositoryID)
    let selectedList = try XCTUnwrap(repository?.selectedList)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, selection: selectedList,
      generation: prepared.context.contextGeneration)
    let capturedListToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let listToken = try XCTUnwrap(capturedListToken)
    let listAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [summary], for: listToken, source: .runtime)
    XCTAssertTrue(listAccepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
    let targetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.pullRequestTargetIDs[summary.id])
    let request = ActionRequest(
      id: "github.open_merge_pull_request_modal", payload: ["target_id": .string(targetID)])
    let requestBaseline = await runner.requestCount()
    XCTAssertTrue(runtime.actionDispatcher.requiresAsyncDispatch(request))
    let dispatch = Task { @MainActor in
      try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        request, context: actionContext,
        runtime: runtime.commandRoutingRuntime, source: "test",
        tracing: appActionTraceContext(
          runtime: runtime, recorder: InMemoryLifecycleRecorder()))
    }
    await gate.waitUntilEntered()
    let production = runtime.gitHubProductionWorkflowCoordinator
    XCTAssertTrue(production.modalCoordinator.windowForTesting?.isVisible == true)
    XCTAssertFalse(production.modalCoordinator.mergeStateForTesting?.canSubmit == true)
    XCTAssertTrue(production.mergeSessions.isEmpty)
    await gate.open()
    let result = try await dispatch.value
    XCTAssertEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "github.open_merge_pull_request_modal")))
    guard case .succeeded = result else { return }

    let requestCount = await runner.requestCount()
    XCTAssertGreaterThan(requestCount, requestBaseline)
    for _ in 0..<200 {
      if !runtime.gitHubProductionWorkflowCoordinator.mergeSessions.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertFalse(production.mergeSessions.isEmpty)
    XCTAssertTrue(production.modalCoordinator.mergeStateForTesting?.canSubmit == true)
    let shouldTerminate = await runtime.applicationWillTerminate().value
    XCTAssertTrue(shouldTerminate)
    if let presentationTask = production.presentationTasks.values.first {
      await presentationTask.value
    }
  }

  func testProductionModalTerminationWaitsForCoordinatorBeginBeforeCancellation() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let runner = GitHubProductionModalTerminationRunner()
    let gate = GitHubModalMutationStartGate()
    let first = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner,
      lifecycleTestSeam: .init(beforeModalMutationStart: { await gate.enterAndWait() }))
    await first.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: first)
    let parentWindow = makeProductionModalParentWindow(context: Self.actionContext(context))
    defer { parentWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: first, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: first, tabID: context.workspaceTabID)
    await runner.observeCancellation {
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    }

    let promptResult = await first.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none, context: Self.actionContext(context))
    _ = try Self.confirmationPrompt(promptResult)
    guard
      await waitUntilGitContext(condition: {
        first.gitHubProductionWorkflowCoordinator.modalCoordinator.windowForTesting?.isVisible
          == true
      })
    else { return XCTFail("Expected confirmation modal to appear") }
    first.gitHubProductionWorkflowCoordinator.modalCoordinator.submitForTesting()
    await gate.waitUntilEntered()
    let dispositionBeforeBegin =
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(dispositionBeforeBegin, .ordinary)

    let termination = first.applicationWillTerminate()
    await gate.open()
    await termination.value

    let cancellationDisposition = await runner.cancellationDisposition
    let record: GitHubDurableUnresolvedMutation
    if case .reconcile(let persisted) = cancellationDisposition {
      record = persisted
    } else {
      return XCTFail(
        "Expected begin handshake to persist before cancellation: \(cancellationDisposition)")
    }
    let second = try makeProductionReconciliationRuntime(
      database: database, directory: directory,
      runner: GitHubProductionReconciliationRunner())
    let restored = await second.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let restoredDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
  }

  func testProductionModalTerminationRetriesFailedPersistenceBeforeCancellation() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let runner = GitHubProductionModalTerminationRunner(closeDuration: .milliseconds(100))
    let first = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner)
    await first.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: first)
    let parentWindow = makeProductionModalParentWindow(context: Self.actionContext(context))
    defer { parentWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: first, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: first, tabID: context.workspaceTabID)
    await runner.observeCancellation {
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    }
    try failUnresolvedWrites(in: database)
    defer { try? allowUnresolvedWrites(in: database) }

    let promptResult = await first.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none, context: Self.actionContext(context))
    _ = try Self.confirmationPrompt(promptResult)
    guard
      await waitUntilGitContext(condition: {
        first.gitHubProductionWorkflowCoordinator.modalCoordinator.windowForTesting?.isVisible
          == true
      })
    else { return XCTFail("Expected confirmation modal to appear") }
    first.gitHubProductionWorkflowCoordinator.modalCoordinator.submitForTesting()
    await runner.waitUntilCloseStarted()
    let termination = first.applicationWillTerminate()
    for _ in 0..<100 {
      if await first.gitHubOperationCoordinator.ownership(for: repositoryID)?.state
        == .persistingUnresolved
      {
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let pendingOwnership =
      await first.gitHubOperationCoordinator.ownership(for: repositoryID)
    XCTAssertEqual(pendingOwnership?.state, .persistingUnresolved)
    try allowUnresolvedWrites(in: database)
    let shouldTerminate = await termination.value
    XCTAssertTrue(shouldTerminate)

    let persistedDisposition =
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    let record: GitHubDurableUnresolvedMutation
    if case .reconcile(let persisted) = persistedDisposition {
      record = persisted
    } else {
      return XCTFail("Expected retry to persist before termination: \(persistedDisposition)")
    }
    let second = try makeProductionReconciliationRuntime(
      database: database, directory: directory,
      runner: GitHubProductionReconciliationRunner())
    let restored = await second.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let restoredDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
  }

  func testProductionModalTerminationCancelsQuitWhenPersistenceRemainsUnavailable() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let runner = GitHubProductionModalTerminationRunner(closeDuration: .milliseconds(100))
    let first = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner)
    await first.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: first)
    let parentWindow = makeProductionModalParentWindow(context: Self.actionContext(context))
    defer { parentWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: first, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: first, tabID: context.workspaceTabID)
    try failUnresolvedWrites(in: database)
    defer { try? allowUnresolvedWrites(in: database) }

    let promptResult = await first.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none, context: Self.actionContext(context))
    _ = try Self.confirmationPrompt(promptResult)
    guard
      await waitUntilGitContext(condition: {
        first.gitHubProductionWorkflowCoordinator.modalCoordinator.windowForTesting?.isVisible
          == true
      })
    else { return XCTFail("Expected confirmation modal to appear") }
    first.gitHubProductionWorkflowCoordinator.modalCoordinator.submitForTesting()
    await runner.waitUntilCloseStarted()
    let checkoutCancellation = GitHubCheckoutCancellationProbe()
    let checkoutTask = Task<GitHubCheckoutResult, Never> {
      do {
        try await Task.sleep(for: .seconds(3_600))
      } catch {
        await checkoutCancellation.record()
      }
      return .commandFailed
    }
    first.gitHubProductionWorkflowCoordinator.activeCheckoutTasks[UUID()] = checkoutTask

    let replies = GitHubTerminationReplyRecorder()
    let appDelegate = AppDelegate(
      recorder: InMemoryLifecycleRecorder(), shouldActivateApplication: { false },
      activateApplication: {}, configureMainMenu: {},
      replyToApplicationShouldTerminate: { replies.record($0) })
    appDelegate.onApplicationShouldTerminate = { first.applicationWillTerminate() }

    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
    for _ in 0..<100 where replies.values.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(replies.values, [false])
    let checkoutWasCancelled = await checkoutCancellation.wasCancelled()
    XCTAssertFalse(checkoutWasCancelled)
    let blockedDisposition =
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(blockedDisposition, .refusedActiveMutation)
    XCTAssertEqual(
      first.gitHubProductionWorkflowCoordinator.modalCoordinator.confirmationStateForTesting?
        .feedback,
      "Quit was cancelled because the GitHub operation could not be saved. Retry Quit after storage recovers."
    )

    try allowUnresolvedWrites(in: database)
    XCTAssertEqual(
      appDelegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
    for _ in 0..<100 where replies.values.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(replies.values, [false, true])
    let persistedDisposition =
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    guard case .reconcile(let record) = persistedDisposition else {
      return XCTFail("Expected retry to persist before termination: \(persistedDisposition)")
    }

    let second = try makeProductionReconciliationRuntime(
      database: database, directory: directory,
      runner: GitHubProductionReconciliationRunner())
    let restored = await second.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let restoredDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
  }

  func testProductionModalTerminationPersistsBeforeCancellingStartedClose() async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let runner = GitHubProductionModalTerminationRunner()
    let first = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner)
    await first.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: first)
    let parentWindow = makeProductionModalParentWindow(context: Self.actionContext(context))
    defer { parentWindow.close() }
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: first, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: first, tabID: context.workspaceTabID)
    await runner.observeCancellation {
      await first.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    }

    let promptResult = await first.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none, context: Self.actionContext(context))
    _ = try Self.confirmationPrompt(promptResult)
    guard
      await waitUntilGitContext(condition: {
        first.gitHubProductionWorkflowCoordinator.modalCoordinator.windowForTesting?.isVisible
          == true
      })
    else { return XCTFail("Expected confirmation modal to appear") }
    first.gitHubProductionWorkflowCoordinator.modalCoordinator.submitForTesting()
    await runner.waitUntilCloseStarted()

    await first.applicationWillTerminate().value

    let cancellationDisposition = await runner.cancellationDisposition
    let record: GitHubDurableUnresolvedMutation
    if case .reconcile(let persisted) = cancellationDisposition {
      record = persisted
    } else {
      return XCTFail("Expected persisted mutation before cancellation: \(cancellationDisposition)")
    }
    XCTAssertEqual(record.kind, .close)
    XCTAssertEqual(record.target, .pullRequest(summary.id))
    let second = try makeProductionReconciliationRuntime(
      database: database, directory: directory,
      runner: GitHubProductionReconciliationRunner())
    let restored = await second.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let restoredDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
  }

  func testTerminationPersistsStartedMutationBeforeRelaunchAndReconcilesBeforeSync()
    async throws
  {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try StorageTestFixture.migratedDatabase()
    let runner = GitHubProductionReconciliationRunner()
    let hook = GitHubDurableTerminationHookProbe()
    let first = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner,
      executorFactory: { _, _ in hook })
    await first.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: first)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: first, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: first, tabID: context.workspaceTabID)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: targetID,
      contextGeneration: context.contextGeneration)
    let close = GitHubWorkflowCoordinator.WorkflowCloseAuthorization(
      binding: GitHubCloseConfirmationBinding(presentation: presentation),
      confirmationID: GitHubConfirmationID())
    hook.configure(
      operationCoordinator: first.gitHubOperationCoordinator,
      authorization: close, pullRequestID: summary.id)

    let promptResult = await first.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none)
    let prompt = try Self.confirmationPrompt(promptResult)
    let mutation = Task { @MainActor in
      await first.gitHubWorkflowCoordinator.closePullRequest(
        targetID: targetID, confirmation: .confirmed(prompt.id))
    }
    await hook.waitUntilProcessStarted()
    let record = try XCTUnwrap(hook.record)
    await first.applicationWillTerminate().value
    _ = await mutation.value
    XCTAssertEqual(hook.events, ["process-started", "persisted", "process-cancelled"])
    XCTAssertEqual(
      try first.activityEventStore.recent(
        limit: 10, filter: ActivityEventFilter(category: .github)
      ).first(where: { $0.draft.id == record.operationID })?.draft.status,
      .blocked)

    let second = try makeProductionReconciliationRuntime(
      database: database, directory: directory, runner: runner)
    await second.reconcileGitFocusedRepoRuntime()
    let restored = await second.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let startupRequests = await runner.snapshot()
    XCTAssertEqual(startupRequests, [])
    let restoredDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
    let secondContext = try resolvedContext(in: second)
    let attached = Self.gitContext(
      localRepositoryID: secondContext.repositoryID, tabID: secondContext.workspaceTabID,
      generation: secondContext.contextGeneration, upstreamRemoteName: nil)
    let secondTargetID = second.gitHubWorkflowCoordinator.captureLocalContext(attached)
    let targetReady = await second.gitHubWorkflowCoordinator.waitUntilTargetReady(secondTargetID)
    XCTAssertTrue(targetReady)
    XCTAssertEqual(
      second.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.open_create_pull_request_modal",
          payload: ["target_id": .string(secondTargetID)]),
        context: Self.actionContext(secondContext)),
      .unavailable(
        ActionUnavailable(
          reason: "GitHub mutations are blocked by an unfinished operation.",
          diagnosticCode: "github_mutation_excluded")))

    let refresh = await second.gitHubWorkflowCoordinator.refresh(targetID: secondTargetID)

    XCTAssertEqual(refresh, .succeeded)
    let finalDisposition =
      await second.gitHubOperationCoordinator.syncDisposition(for: repositoryID)
    XCTAssertEqual(finalDisposition, .ordinary)
    let kinds = await runner.snapshot()
    XCTAssertEqual(Set(kinds.prefix(2)), [.pullRequestDetail, .checks])
    XCTAssertEqual(Array(kinds.dropFirst(2)), [.repository, .list, .head])
    let reconciledActivity = try XCTUnwrap(
      second.activityEventStore.recent(
        limit: 10, filter: ActivityEventFilter(category: .github)
      ).first(where: { $0.draft.id == record.operationID }))
    XCTAssertEqual(reconciledActivity.draft.actionID, "github.close_pull_request")
    XCTAssertEqual(reconciledActivity.draft.status, .succeeded)
    XCTAssertEqual(reconciledActivity.draft.metadata["result"], .string("applied"))
  }

  private func makeProductionModalParentWindow(context: ActionContextSnapshot) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    AppShellRouteContextProvider.registerActionContext(for: window) { context }
    return window
  }

  private func makeProductionReconciliationRuntime(
    database: AppDatabase, directory: URL, runner: any GitHubHTTPExecuting,
    executorFactory: GitHubWorkflowExecutorFactory? = nil,
    lifecycleTestSeam: GitHubProductionWorkflowCoordinator.LifecycleTestSeam = .init()
  ) throws -> IbudoRuntime {
    if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
      try GitHubHTTPTestPayload.prepareRepository(at: directory)
    }
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in }, defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubHTTPExecutor: runner,
      githubWorkflowExecutorFactory: executorFactory,
      githubWorkflowLifecycleTestSeam: lifecycleTestSeam)
  }

  private func failUnresolvedWrites(in database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_github_unresolved_write
          BEFORE INSERT ON github_cache
          WHEN NEW.cache_key LIKE 'github:unresolved:v1:%'
          BEGIN
            SELECT RAISE(FAIL, 'injected github persistence failure');
          END
          """)
    }
  }

  private func allowUnresolvedWrites(in database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(sql: "DROP TRIGGER IF EXISTS fail_github_unresolved_write")
    }
  }

  private func productionCheckoutTerminationFixture(
    workingTreeDirty: Bool
  ) async throws -> (
    runtime: IbudoRuntime, production: GitHubProductionWorkflowCoordinator,
    runner: GitHubProductionModalTerminationRunner, context: GitFocusedRepoContext,
    targetID: String, directory: URL,
    authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) {
    let directory = try runtimeTemporaryDirectory()
    let runner = GitHubProductionModalTerminationRunner()
    var injectedProduction: GitHubProductionWorkflowCoordinator?
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory,
      runner: runner,
      executorFactory: { runtime, _ in
        let production = GitHubProductionWorkflowCoordinator(
          executor: runner,
          gitRunner: GitHubCheckoutObservationGitRunner(
            root: directory.path,
            fullRef: "refs/heads/main",
            objectID: try! GitObjectID(String(repeating: "b", count: 40)),
            workingTreeDirty: workingTreeDirty,
            onFetch: { await runner.performCheckout() }),
          operationQueue: runtime.gitOperationQueue,
          operationCoordinator: runtime.gitHubOperationCoordinator,
          runCleanup: runtime.gitHubRunCleanup,
          focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
          runtimeProvider: { runtime })
        injectedProduction = production
        return production
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary, workingTreeDirty: workingTreeDirty)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: runtime, tabID: context.workspaceTabID)
    let production = try XCTUnwrap(injectedProduction)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: prepared.binding, currentQuery: prepared.query,
      pullRequest: summary, createCapability: nil,
      workspaceTabID: prepared.context.workspaceTabID,
      localFullRef: prepared.query.localFullRef,
      localHeadObjectID: prepared.query.localHeadObjectID,
      workingTreeDirty: workingTreeDirty)
    return (runtime, production, runner, prepared.context, targetID, directory, authority)
  }
}

private actor GitHubCheckoutCancellationProbe {
  private var cancelled = false

  func record() { cancelled = true }
  func wasCancelled() -> Bool { cancelled }
}

private actor GitHubProductionModalTerminationRunner: GitHubHTTPExecuting {
  typealias CancellationObservation = @Sendable () async -> GitHubSyncDisposition

  private var closeStarted = false
  private var closeWaiters: [CheckedContinuation<Void, Never>] = []
  private var cancellationObservation: CancellationObservation?
  private(set) var cancellationDisposition: GitHubSyncDisposition = .ordinary
  private let closeDuration: Duration
  private var checkoutStarted = false
  private var checkoutCancelled = false
  private var requests = 0
  private let mergeAuthorityGate: GitHubModalMutationStartGate?

  init(
    closeDuration: Duration = .seconds(2),
    mergeAuthorityGate: GitHubModalMutationStartGate? = nil
  ) {
    self.closeDuration = closeDuration
    self.mergeAuthorityGate = mergeAuthorityGate
  }

  func observeCancellation(_ observation: @escaping CancellationObservation) {
    cancellationObservation = observation
  }

  func waitUntilCloseStarted() async {
    guard !closeStarted else { return }
    await withCheckedContinuation { closeWaiters.append($0) }
  }

  func waitUntilCheckoutStarted() async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !checkoutStarted && ContinuousClock.now < deadline {
      do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
    }
    return checkoutStarted
  }

  func checkoutWasCancelled() -> Bool { checkoutCancelled }
  func checkoutStoppedOrNotStarted() -> Bool { !checkoutStarted || checkoutCancelled }
  func requestCount() -> Int { requests }

  func performCheckout() async -> GitCommandResult {
    checkoutStarted = true
    do { try await Task.sleep(for: .seconds(30)) } catch {}
    checkoutCancelled = Task.isCancelled
    return GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: -1,
      commandSummary: "git fetch", cancelled: Task.isCancelled, didStart: true)
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    requests += 1
    let query = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
    if request.method == .patch {
      closeStarted = true
      let waiters = closeWaiters
      closeWaiters.removeAll()
      waiters.forEach { $0.resume() }
      do { try await Task.sleep(for: closeDuration) } catch {}
      if Task.isCancelled, let cancellationObservation {
        cancellationDisposition = await cancellationObservation()
      }
      return GitHubHTTPResult(
        outcome: .uncertain, failure: Task.isCancelled ? .cancelled : .transport)
    }
    guard !Task.isCancelled else { return .init(outcome: .uncertain, failure: .cancelled) }
    if query.contains("commits(last:1)") { return success(GitHubHTTPTestPayload.emptyChecks) }
    if query.contains("isCrossRepository") {
      let output = """
        {"number":12,"title":"Pull request","state":"OPEN","isDraft":false,
        "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
        "headRepository":{"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository"},
        "isCrossRepository":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",
        "url":"https://github.com/owner/repository/pull/12","updatedAt":"2026-08-01T00:00:00Z"}
        """
      return success(GitHubHTTPTestPayload.wrap(output, kind: .pullRequestDetail))
    }
    if query.contains("defaultBranchRef") {
      let output = """
        {"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository",
        "defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,
        "squashMergeAllowed":true,"rebaseMergeAllowed":true,
        "viewerDefaultMergeMethod":"MERGE"}
        """
      return success(GitHubHTTPTestPayload.wrap(output, kind: .repository))
    }
    if request.path == "graphql" {
      if let input = request.body.flatMap({ String(data: $0, encoding: .utf8) }),
        input.contains("qualifiedName")
      {
        let output = """
          {"data":{"repository":{"owner":{"__typename":"User","login":"owner"},
          "ref":{"target":{"oid":"\(String(repeating: "b", count: 40))"}}}}}
          """
        return success(output)
      }
      await mergeAuthorityGate?.enterAndWait()
      let output = """
        {"data":{"repository":{"pullRequest":{"baseRefName":"main",
        "viewerCanEnableAutoMerge":true,"mergeQueue":null,
        "mergeQueueEntry":null,"autoMergeRequest":null}}}}
        """
      return success(output)
    }
    if request.method == .get { return success("[]") }
    return .init(statusCode: 500)
  }

  private func success(_ json: String) -> GitHubHTTPResult {
    .init(body: Data(json.utf8), statusCode: 200)
  }

}

private actor GitHubModalMutationStartGate {
  private var entered = false
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []
  private var release: CheckedContinuation<Void, Never>?

  func enterAndWait() async {
    entered = true
    let waiters = entryWaiters
    entryWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
    await withCheckedContinuation { release = $0 }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { entryWaiters.append($0) }
  }

  func open() {
    release?.resume()
    release = nil
  }
}

@MainActor
private final class GitHubTerminationReplyRecorder {
  private(set) var values: [Bool] = []

  func record(_ value: Bool) {
    values.append(value)
  }
}
