import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  func testDetachedLocalIdentityPreservesHeadAndDirtyStateWithoutSymbolicRef() throws {
    let objectID = String(repeating: "d", count: 40)
    let repositoryID = GitRepositoryID(root: "/repo")
    let snapshot = GitRepositorySnapshot(
      repositoryID: repositoryID, displayName: "repository",
      branch: GitBranchSnapshot(
        isDetached: true, detachedHeadOID: objectID),
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]))

    let identity = try XCTUnwrap(GitHubWorkflowCoordinator.localIdentity(snapshot))

    XCTAssertNil(identity.fullRef)
    XCTAssertEqual(identity.objectID.rawValue, objectID)
    XCTAssertTrue(identity.workingTreeDirty)
    XCTAssertNil(identity.upstream)
  }

  func testProductionCheckoutRevalidatesGitHubStateAfterQueueWait() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(
      repositoryID: repositoryID,
      headObjectID: GitObjectID(String(repeating: "c", count: 40)))
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: prepared.binding, currentQuery: prepared.query,
      pullRequest: summary, createCapability: nil,
      workspaceTabID: prepared.context.workspaceTabID,
      localFullRef: prepared.query.localFullRef,
      localHeadObjectID: prepared.query.localHeadObjectID)
    let gate = GitHubCheckoutQueueGate()
    let queue = GitOperationQueue(beforeStartGateOpen: { await gate.pause() })
    let githubRunner = GitHubProductionReconciliationRunner()
    let gitRunner = GitHubCheckoutObservationGitRunner(
      root: prepared.context.repositoryID.root,
      fullRef: prepared.query.localFullRef,
      objectID: prepared.query.localHeadObjectID)
    let coordinator = GitHubProductionWorkflowCoordinator(
      commandRunner: githubRunner, gitRunner: gitRunner,
      operationQueue: queue, operationCoordinator: runtime.gitHubOperationCoordinator,
      runCleanup: runtime.gitHubRunCleanup,
      focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      runtimeProvider: { runtime })
    let presentation = GitHubWorkflowCoordinator.WorkflowPresentationInvocation(
      targetID: prepared.targetID, authority: authority)
    let preparedCheckout = await coordinator.prepareCheckout(presentation)
    let authorization = try XCTUnwrap(preparedCheckout)
    let mutation = Task { @MainActor in
      await coordinator.checkout(
        GitHubWorkflowCoordinator.WorkflowMutationInvocation(
          targetID: prepared.targetID, authority: authority,
          formID: nil, confirmationID: nil,
          authorization: .checkout(authorization), operationID: "checkout-after-wait",
          publishOperationState: {}))
    }

    await gate.waitUntilPaused()
    await gate.open()
    let result = await mutation.value
    let commandKinds = await githubRunner.snapshot()

    XCTAssertEqual(result.outcome, .notApplied)
    XCTAssertFalse(commandKinds.contains(.unexpected))
  }

  func testFreshListDuplicateRetainsItsOwnAuthorityWhenCurrentIsStale() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, filter: .open,
      generation: prepared.context.contextGeneration)
    let capturedListToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let listToken = try XCTUnwrap(capturedListToken)
    let listAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [summary], for: listToken, source: .runtime)
    XCTAssertTrue(listAccepted)
    let capturedCurrentToken = await runtime.gitHubRepositoryStore.beginCurrentRead(
      binding: prepared.binding, query: prepared.query)
    let currentToken = try XCTUnwrap(capturedCurrentToken)
    await runtime.gitHubRepositoryStore.failCurrent(.timeout, for: currentToken)

    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(prepared.context)
    let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)
    let projection = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection)
    let listTargetID = try XCTUnwrap(projection.pullRequestTargetIDs[summary.id])

    XCTAssertNil(projection.currentPullRequestTargetID)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.close_pull_request",
          payload: ["target_id": .string(listTargetID)]),
        context: Self.actionContext(prepared.context)),
      .available)
  }

  func testFailedListRetainsTargetsForVisiblePullRequestRows() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let probe = GitHubWorkflowHookProbe()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubWorkflowExecutorFactory: { _, _ in probe })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, filter: .open,
      generation: prepared.context.contextGeneration)
    let capturedAcceptedToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let acceptedToken = try XCTUnwrap(capturedAcceptedToken)
    let listAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [summary], for: acceptedToken, source: .runtime)
    XCTAssertTrue(listAccepted)
    let capturedFailedToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let failedToken = try XCTUnwrap(capturedFailedToken)
    await runtime.gitHubRepositoryStore.failList(.timeout, for: failedToken)

    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)

    let projection = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection)
    XCTAssertEqual(
      projection.repository?.lists[.initial]?.refreshState,
      .failedRetainingData)
    let targetID = try XCTUnwrap(projection.pullRequestTargetIDs[summary.id])

    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.close_pull_request",
          payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(prepared.context)),
      .available)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.open_merge_pull_request_modal",
          payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(prepared.context)),
      .available)
    let closePresentation = await runtime.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none)
    XCTAssertNoThrow(try Self.confirmationPrompt(closePresentation))
    let mergePresentation = await runtime.gitHubWorkflowCoordinator.openMergePullRequest(
      targetID: targetID)
    XCTAssertEqual(mergePresentation, .succeeded)
    XCTAssertEqual(probe.actionIDs, ["github.open_merge_pull_request_modal"])
  }

  func testConfirmationPromptFormatsCloseAndOptionalCheckoutNotice() throws {
    let localRepositoryID = GitRepositoryID(root: "/repo")
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let headRepositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "fork/repository")
    let summary = try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repositoryID, number: 12),
      title: "Structured confirmation", state: .open, isDraft: false,
      baseRefName: "release", headRefName: "topic",
      headObjectID: try GitObjectID(String(repeating: "d", count: 40)),
      headRepositoryID: headRepositoryID, crossRepository: .yes,
      mergeability: .mergeable, mergeState: .clean,
      url: URL(string: "https://github.com/owner/repository/pull/12")!,
      updatedAt: Date())
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: "target", contextGeneration: 1)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: try GitHubRepositoryBinding(
        localRepositoryID: localRepositoryID, repositoryID: repositoryID,
        contextGeneration: 1),
      currentQuery: nil, pullRequest: summary, createCapability: nil)
    let checkoutContext = GitHubCheckoutLiveContext(
      presentation: presentation, localRepositoryID: localRepositoryID,
      localFullRef: "refs/heads/main",
      localHeadObjectID: try GitObjectID(String(repeating: "b", count: 40)),
      workingTreeDirty: true)
    let dirtyCheckout = GitHubWorkflowCoordinator.confirmationPrompt(
      id: "dirty", authority: authority, consequence: .checkout,
      authorization: .checkout(
        GitHubCheckoutAuthorization(
          context: checkoutContext, confirmationID: GitHubConfirmationID())))
    XCTAssertEqual(
      dirtyCheckout.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Structured confirmation
      Notice: Git may refuse because the working tree has local changes.
      """)

    let cleanCheckout = GitHubWorkflowCoordinator.confirmationPrompt(
      id: "clean", authority: authority, consequence: .checkout,
      authorization: .checkout(
        GitHubCheckoutAuthorization(
          context: GitHubCheckoutLiveContext(
            presentation: presentation, localRepositoryID: localRepositoryID,
            localFullRef: "refs/heads/main",
            localHeadObjectID: checkoutContext.localHeadObjectID,
            workingTreeDirty: false),
          confirmationID: GitHubConfirmationID())))
    XCTAssertEqual(
      cleanCheckout.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Structured confirmation
      """)

    let close = GitHubWorkflowCoordinator.confirmationPrompt(
      id: "close", authority: authority, consequence: .close,
      authorization: .close(
        GitHubWorkflowCoordinator.WorkflowCloseAuthorization(
          binding: GitHubCloseConfirmationBinding(presentation: presentation),
          confirmationID: GitHubConfirmationID())))
    XCTAssertEqual(
      close.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Structured confirmation
      Base: release
      Head: github.com/fork/repository:topic
      """)
  }

  func testCheckoutAndCloseUseTargetBoundOneUseConfirmations() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let probe = GitHubConfirmationHookProbe()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubWorkflowExecutorFactory: { _, _ in probe })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let headRepositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "fork/repository")
    let headObjectID = try GitObjectID(String(repeating: "d", count: 40))
    let summary = try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repositoryID, number: 12),
      title: "Close-bound title", state: .open, isDraft: false,
      baseRefName: "release", headRefName: "topic", headObjectID: headObjectID,
      headRepositoryID: headRepositoryID, crossRepository: .yes,
      mergeability: .mergeable, mergeState: .clean,
      url: URL(string: "https://github.com/owner/repository/pull/12")!,
      updatedAt: Date())
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: summary,
      workingTreeDirty: true)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: runtime, tabID: context.workspaceTabID)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: targetID,
      contextGeneration: context.contextGeneration)
    let checkoutContext = GitHubCheckoutLiveContext(
      presentation: presentation, localRepositoryID: context.repositoryID,
      localFullRef: "refs/heads/main",
      localHeadObjectID: try GitObjectID(String(repeating: "b", count: 40)),
      workingTreeDirty: true)
    let dirtyCheckout = GitHubCheckoutAuthorization(
      context: checkoutContext, confirmationID: GitHubConfirmationID())
    let closeAuthorization = GitHubWorkflowCoordinator.WorkflowCloseAuthorization(
      binding: GitHubCloseConfirmationBinding(presentation: presentation),
      confirmationID: GitHubConfirmationID())
    probe.checkoutAuthorization = dirtyCheckout
    probe.closeAuthorization = closeAuthorization

    let checkoutPresentation = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
      targetID: targetID, confirmation: .none)
    let checkoutPrompt = try Self.confirmationPrompt(checkoutPresentation)
    XCTAssertEqual(
      checkoutPrompt.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Close-bound title
      Notice: Git may refuse because the working tree has local changes.
      """)
    XCTAssertEqual(probe.presentations.map(\.consequence), [.checkout])
    XCTAssertEqual(probe.mutationActionIDs, [])
    XCTAssertEqual(
      try runtime.activityEventStore.count(filter: ActivityEventFilter(category: .github)), 0)

    let mismatched = await runtime.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .confirmed(checkoutPrompt.id))
    XCTAssertEqual(mismatched, .unavailable(GitHubActionHandlers.missingConfirmation()))
    let replay = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
      targetID: targetID, confirmation: .confirmed(checkoutPrompt.id))
    XCTAssertEqual(replay, .unavailable(GitHubActionHandlers.missingConfirmation()))
    XCTAssertEqual(probe.mutationActionIDs, [])

    let secondPresentation = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
      targetID: targetID, confirmation: .none)
    let secondPrompt = try Self.confirmationPrompt(secondPresentation)
    let confirmedCheckout = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
      targetID: targetID, confirmation: .confirmed(secondPrompt.id))
    XCTAssertEqual(
      confirmedCheckout,
      .succeeded(ActionDispatchReceipt(actionID: "github.checkout_pull_request")))

    let closePresentation = await runtime.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .none)
    let closePrompt = try Self.confirmationPrompt(closePresentation)
    XCTAssertEqual(
      closePrompt.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Close-bound title
      Base: release
      Head: github.com/fork/repository:topic
      """)

    let deletedHeadObjectID = try GitObjectID(String(repeating: "e", count: 40))
    let deletedSummary = try GitHubPullRequestSummary(
      id: summary.id, title: "Deleted-fork title", state: .open, isDraft: false,
      baseRefName: "release", headRefName: "orphan",
      headObjectID: deletedHeadObjectID, headRepositoryID: nil,
      crossRepository: .unknown, mergeability: .unknown, mergeState: .unknown,
      url: summary.url, updatedAt: Date())
    let deletedPresentation = try GitHubPullRequestPresentationIdentity(
      summary: deletedSummary, acceptedTargetID: targetID,
      contextGeneration: context.contextGeneration)
    let deletedPrompt = GitHubWorkflowCoordinator.confirmationPrompt(
      id: "deleted-fork",
      authority: GitHubWorkflowCoordinator.WorkflowAuthority(
        binding: prepared.binding, currentQuery: prepared.query,
        pullRequest: summary, createCapability: nil), consequence: .close,
      authorization: .close(
        GitHubWorkflowCoordinator.WorkflowCloseAuthorization(
          binding: GitHubCloseConfirmationBinding(presentation: deletedPresentation),
          confirmationID: GitHubConfirmationID())))
    XCTAssertEqual(
      deletedPrompt.message,
      """
      Repo: github.com/owner/repository
      Number: #12
      Title: Deleted-fork title
      Base: release
      Head: deleted fork:orphan
      """)
    let confirmedClose = await runtime.gitHubWorkflowCoordinator.closePullRequest(
      targetID: targetID, confirmation: .confirmed(closePrompt.id))
    XCTAssertEqual(
      confirmedClose,
      .succeeded(ActionDispatchReceipt(actionID: "github.close_pull_request")))
    XCTAssertEqual(
      probe.mutationActionIDs,
      ["github.checkout_pull_request", "github.close_pull_request"])
    XCTAssertEqual(
      probe.mutationAuthorizations,
      [.checkout(dirtyCheckout), .close(closeAuthorization)])
    XCTAssertEqual(
      try runtime.activityEventStore.count(filter: ActivityEventFilter(category: .github)), 2)
    XCTAssertEqual(prepared.binding.repositoryID, repositoryID)
  }

  func testTerminationRejectsNewDispatchAndAwaitsActiveMutationClassification() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = GitHubTerminationHookProbe()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubWorkflowExecutorFactory: { _, _ in gate })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    _ = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: runtime, tabID: context.workspaceTabID)

    let mutation = Task { @MainActor in
      await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
        targetID: targetID, confirmation: .none)
    }
    await gate.waitUntilMutationStarted()
    let termination = runtime.applicationWillTerminate()
    await gate.waitUntilPresentationsTerminated()

    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.checkout_pull_request", payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(context)),
      .unavailable(GitHubWorkflowCoordinator.terminationUnavailable()))
    let refused = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
      targetID: targetID, confirmation: .none)
    XCTAssertEqual(refused, .unavailable(GitHubWorkflowCoordinator.terminationUnavailable()))
    XCTAssertEqual(gate.mutationStartCount(), 1)

    let mutationResult = await mutation.value
    XCTAssertEqual(
      mutationResult,
      .unavailable(GitHubActionHandlers.unavailableRuntime()))
    await termination.value
    XCTAssertEqual(gate.terminationCount(), 1)
    XCTAssertEqual(
      try runtime.activityEventStore.count(filter: ActivityEventFilter(category: .github)), 1)
  }

  func testTerminationCancelsAndAwaitsBlockedGitHubRead() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration)
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let gate = GitHubCancellableReadProbe()
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in try await gate.block() },
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let targetID = coordinator.captureLocalContext(attached)
    let ready = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(ready)

    let refresh = Task { @MainActor in await coordinator.refresh(targetID: targetID) }
    await gate.waitUntilStarted()
    let termination = coordinator.applicationWillTerminate()
    await termination.value
    await gate.waitUntilCancelled()
    let refreshResult: GitActionResult = await refresh.value
    XCTAssertNotEqual(refreshResult, .succeeded)
  }
}
