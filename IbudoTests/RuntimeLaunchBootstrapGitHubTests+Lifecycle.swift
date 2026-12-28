import AppKit
import Foundation
@testable import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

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
      executor: githubRunner, gitRunner: gitRunner,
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

    try await gate.waitUntilPaused()
    await gate.open()
    let result = await mutation.value
    let commandKinds = await githubRunner.snapshot()

    XCTAssertEqual(result.outcome, .notApplied)
    XCTAssertFalse(commandKinds.contains(.unexpected))
  }

  func testAResultIsReportedAfterItsForwardedWorkspaceIsGone() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = Self.actionContext(try resolvedContext(in: runtime))
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
      backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.orderFront(nil)
    defer { parent.close() }
    var lostWorkspace: @MainActor () -> Void = {}
    let production = GitHubProductionWorkflowCoordinator(
      executor: GitHubProductionReconciliationRunner(), gitRunner: runtime.gitCommandRunner,
      operationQueue: runtime.gitOperationQueue,
      operationCoordinator: runtime.gitHubOperationCoordinator,
      runCleanup: runtime.gitHubRunCleanup,
      focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      dispatchModal: { _, _, _ in
        lostWorkspace()
        return .unavailable(
          ActionUnavailable(
            reason: "The pull request close outcome is unresolved.",
            diagnosticCode: "github_close_unresolved"))
      })
    lostWorkspace = { [weak production] in production?.discardForwardedPresentation() }
    let sheet = Task {
      await production.modalCoordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.close_pull_request", targetID: "target", context: context,
          prompt: ActionConfirmationPrompt(
            id: "close", title: "Close Pull Request", message: "Close #7.", destructive: true)))
    }
    try await waitForGitTest("sheet") { production.modalCoordinator.isPresenting }
    var reported: [String] = []
    let presenter = GestureFailurePresenter { title, message in reported += [title, message] }
    GestureFailurePresenter.$override.withValue(presenter) {
      production.modalCoordinator.submitForTesting()
    }

    let outcome = await sheet.value
    XCTAssertEqual(outcome, .invalidated)
    try await waitForGitTest("report") { !reported.isEmpty }
    XCTAssertEqual(
      reported, ["Action not confirmed", "The pull request close outcome is unresolved."])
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
      mergeability: .mergeable,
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
      mergeability: .mergeable,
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
      crossRepository: .unknown, mergeability: .unknown,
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
      localBinding: try await Self.verifiedGitHubCacheOwner(),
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

    var earlyResult: ActionDispatchResult?
    let mutation = Task { @MainActor in
      let result = await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
        targetID: targetID, confirmation: .none)
      earlyResult = result
      return result
    }
    defer {
      mutation.cancel()
      gate.cancelActiveMutations()
    }
    _ = await waitUntilGitContext {
      gate.mutationStartCount() > 0 || earlyResult != nil
    }
    guard gate.mutationStartCount() == 1 else {
      return XCTFail("Expected checkout to start, got \(String(describing: earlyResult))")
    }
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.checkoutProgress[context.repositoryID], .running)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(id: "github.cancel_checkout", payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(context)), .available)
    _ = await runtime.gitHubWorkflowCoordinator.cancelCheckout(targetID: targetID)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.checkoutProgress[context.repositoryID], .cancelling)
    let termination = runtime.applicationWillTerminate()
    guard await waitUntilGitContext(condition: { gate.terminationCount() > 0 }) else {
      return XCTFail("Expected termination to reach the workflow executor")
    }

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
    XCTAssertNil(runtime.gitHubWorkflowCoordinator.checkoutProgress[context.repositoryID])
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
    try await gate.waitUntilStarted()
    let termination = coordinator.applicationWillTerminate()
    await termination.value
    try await gate.waitUntilCancelled()
    let refreshResult: GitActionResult = await refresh.value
    XCTAssertNotEqual(refreshResult, .succeeded)
  }

  func testGitRemoteRefreshDoesNotStartReadAfterTerminationBegins() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = GitHubTerminationPresentationGate()
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory, executor: gate)
    let currentBaseline = await fixture.currentProbe.readCount()
    let listBaseline = await fixture.listProbe.readCount()

    let termination = fixture.coordinator.applicationWillTerminate()
    try await gate.waitUntilEntered()
    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.context.repositoryID, effect: .currentBranchAndLists)

    let currentReadCount = await fixture.currentProbe.readCount()
    let listReadCount = await fixture.listProbe.readCount()
    XCTAssertEqual(currentReadCount, currentBaseline)
    XCTAssertEqual(listReadCount, listBaseline)
    gate.open()
    let terminated = await termination.value
    XCTAssertTrue(terminated)
  }

  func testGitRemoteRefreshRebindsPostPullHeadBeforeCurrentAndListReads() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(directory: directory)
    let updatedObjectID = String(repeating: "c", count: 40)
    let updated = Self.gitContext(
      localRepositoryID: fixture.context.repositoryID,
      tabID: fixture.context.workspaceTabID,
      generation: fixture.context.contextGeneration,
      localObjectID: updatedObjectID,
      remoteObjectID: updatedObjectID)
    fixture.runtime.gitFocusedRepoRuntimeStore.model(for: fixture.context.workspaceTabID)?
      .replaceStateForTesting(.resolved(updated))
    let currentBaseline = await fixture.currentProbe.readCount()
    let listBaseline = await fixture.listProbe.readCount()

    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.context.repositoryID,
      effect: .currentBranchAndLists)

    let currentQuery = await fixture.currentProbe.query()
    let listQuery = await fixture.listProbe.query()
    let currentCount = await fixture.currentProbe.readCount()
    let listCount = await fixture.listProbe.readCount()
    XCTAssertEqual(currentCount, currentBaseline + 1)
    XCTAssertEqual(listCount, listBaseline + 1)
    XCTAssertEqual(currentQuery?.localHeadObjectID.rawValue, updatedObjectID)
    XCTAssertEqual(currentQuery?.head.objectID?.rawValue, updatedObjectID)
    XCTAssertEqual(listQuery?.generation, fixture.context.contextGeneration)
  }

  func testGitRemoteRefreshAfterPushRereadsChecksOfTheNewHead() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let oldHead = try GitObjectID(String(repeating: "a", count: 40))
    let newHead = try GitObjectID(String(repeating: "c", count: 40))
    let checkProbe = GitHubCheckReadProbe(head: oldHead)
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory,
      listResult: [try Self.pullRequest(repositoryID: repositoryID, headObjectID: oldHead)],
      checkProbe: checkProbe)
    let id = try GitHubPullRequestID(repositoryID: repositoryID, number: 12)
    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.context.repositoryID, effect: .currentBranchAndLists)
    let before = await fixture.store.model(for: fixture.context.repositoryID)?.checks[id]?.value
    XCTAssertEqual(before?.headObjectID, oldHead)

    await fixture.listProbe.returning([
      try Self.pullRequest(repositoryID: repositoryID, headObjectID: newHead)
    ])
    await checkProbe.returning(head: newHead)
    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.context.repositoryID, effect: .currentBranchAndLists)

    let after = await fixture.store.model(for: fixture.context.repositoryID)?.checks[id]?.value
    XCTAssertEqual(after?.headObjectID, newHead)
    let reads = await checkProbe.snapshot()
    XCTAssertEqual(reads, [id, id])
  }

  func testGitRemoteRefreshRebindsPublishedUpstreamBeforeCurrentAndListReads() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory, initialUpstreamRemoteName: nil)
    let publishedObjectID = String(repeating: "b", count: 40)
    let published = Self.gitContext(
      localRepositoryID: fixture.context.repositoryID,
      tabID: fixture.context.workspaceTabID,
      generation: fixture.context.contextGeneration,
      localObjectID: publishedObjectID,
      remoteObjectID: publishedObjectID)
    fixture.runtime.gitFocusedRepoRuntimeStore.model(for: fixture.context.workspaceTabID)?
      .replaceStateForTesting(.resolved(published))
    let currentBaseline = await fixture.currentProbe.readCount()
    let listBaseline = await fixture.listProbe.readCount()

    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.context.repositoryID,
      effect: .currentBranchAndLists)

    let currentQuery = await fixture.currentProbe.query()
    let currentCount = await fixture.currentProbe.readCount()
    let listCount = await fixture.listProbe.readCount()
    XCTAssertEqual(currentCount, currentBaseline + 1)
    XCTAssertEqual(listCount, listBaseline + 1)
    XCTAssertEqual(currentQuery?.localHeadObjectID.rawValue, publishedObjectID)
    XCTAssertEqual(currentQuery?.head.objectID?.rawValue, publishedObjectID)
  }

  func testTerminationAwaitsInFlightGitRemoteRefreshRead() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory, listSuspends: true)
    let refresh = Task { @MainActor in
      await fixture.coordinator.refreshAfterGitRemoteSync(
        localRepositoryID: fixture.context.repositoryID, effect: .currentBranchAndLists)
    }
    try await fixture.listProbe.waitUntilStarted()
    let completion = GitHubAsyncCompletionProbe()
    let termination = fixture.coordinator.applicationWillTerminate()
    let terminationWait = Task {
      _ = await termination.value
      await completion.recordCompletion()
    }
    try await fixture.listProbe.waitUntilCancelled()

    let readWasCancelled = await fixture.listProbe.wasCancelled()
    let completedBeforeRelease = await completion.isCompleted()
    XCTAssertTrue(readWasCancelled)
    XCTAssertFalse(completedBeforeRelease)
    await fixture.listProbe.release()
    await refresh.value
    await terminationWait.value
    let completedAfterRelease = await completion.isCompleted()
    XCTAssertTrue(completedAfterRelease)
  }

  func testTrackedReadRejectsInterReadAdmissionAfterTerminationBegins() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let headProbe = GitHubCancellationReturningHeadReadProbe()
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory, headProbe: headProbe)
    let currentBaseline = await fixture.currentProbe.readCount()
    await headProbe.arm()
    let refresh = Task { @MainActor in
      await fixture.coordinator.refreshAfterGitRemoteSync(
        localRepositoryID: fixture.context.repositoryID, effect: .currentBranchPullRequest)
    }
    try await headProbe.waitUntilStarted()
    let completion = GitHubAsyncCompletionProbe()
    let termination = fixture.coordinator.applicationWillTerminate()
    let terminationWait = Task {
      _ = await termination.value
      await completion.recordCompletion()
    }
    try await headProbe.waitUntilCancelled()

    let headWasCancelled = await headProbe.wasCancelled()
    let completedBeforeRelease = await completion.isCompleted()
    XCTAssertTrue(headWasCancelled)
    XCTAssertFalse(completedBeforeRelease)
    await headProbe.release()
    await refresh.value
    await terminationWait.value
    let currentReadCount = await fixture.currentProbe.readCount()
    let completedAfterRelease = await completion.isCompleted()
    XCTAssertEqual(currentReadCount, currentBaseline)
    XCTAssertTrue(completedAfterRelease)
  }

  func testFailedHeadLookupAfterACheckoutIsNotReportedAsNoPullRequest() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let headProbe = GitHubCancellationReturningHeadReadProbe()
    let fixture = try await makeGitRemoteRefreshLifecycleFixture(
      directory: directory, headProbe: headProbe, focusedRepoIsPublished: true)
    await headProbe.fail(GitHubServiceError.timeout)

    await fixture.coordinator.refreshCurrentAfterLocalMutation(
      workspaceTabID: fixture.context.workspaceTabID)

    let current = await fixture.store.model(for: fixture.context.repositoryID)?.current
    XCTAssertEqual(current?.refreshState, .failedRetainingData)
    XCTAssertEqual(current?.lastError, .timeout)
  }

  private static func publishedModel(_ repositoryID: GitRepositoryID) -> GitRepositoryStoreModel {
    let snapshot = gitContext(localRepositoryID: repositoryID, tabID: "tab", generation: 1).snapshot!
    return GitRepositoryStoreModel(
      repoRoot: repositoryID.root, currentSnapshot: snapshot, lastKnownGoodSnapshot: snapshot)
  }

  private func makeGitRemoteRefreshLifecycleFixture(
    directory: URL, listSuspends: Bool = false, listResult: [GitHubPullRequestSummary] = [],
    checkProbe: GitHubCheckReadProbe? = nil,
    executor: any GitHubWorkflowExecuting = GitHubWorkflowExecutorTestDouble(),
    headProbe: GitHubCancellationReturningHeadReadProbe? = nil,
    initialUpstreamRemoteName: String? = "team", focusedRepoIsPublished: Bool = false
  ) async throws -> (
    runtime: IbudoRuntime, coordinator: GitHubWorkflowCoordinator,
    context: GitFocusedRepoContext,
    currentProbe: GitHubCurrentQueryProbe, listProbe: GitHubListQueryProbe,
    store: GitHubRepositoryStore
  ) {
    let publishedRefresh: GitFocusedRepoRuntimeRefresher = { request in
      let model = await Self.publishedModel(GitRepositoryID(root: request.repoRoot))
      return GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: request.repoRoot, requestID: GitRequestID("published"), refreshGeneration: 1,
          operationID: request.operationID, workspaceID: request.workspaceID,
          workspaceTabID: request.workspaceTabID, paneContentID: request.sourcePaneContentID,
          panelMode: request.panelMode.rawValue, diffSource: request.diffSource),
        snapshot: model.currentSnapshot, model: model, error: nil)
    }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      },
      gitRepositoryCacheLookup: { focusedRepoIsPublished ? await Self.publishedModel($0) : nil },
      gitRepositoryRefresh: focusedRepoIsPublished ? publishedRefresh : nil)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration,
      upstreamRemoteName: initialUpstreamRemoteName)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let currentProbe = GitHubCurrentQueryProbe()
    let listProbe = GitHubListQueryProbe(result: listResult, suspends: listSuspends)
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in }, loadUnresolved: { [] }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in }, loadBinding: { _ in repositoryID },
      saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        }, current: { query in await currentProbe.read(query) },
        list: { query in await listProbe.read(query) },
        checks: GitHubCheckReadProbe.reader(checkProbe)),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in throw GitHubRuntimeTestError.unexpectedRead },
      resolvePublishedHead: { _, upstream in
        if let headProbe {
          return try await headProbe.read(repositoryID: repositoryID, upstream: upstream)
        }
        return try GitHubHeadRefIdentity(
          repositoryID: repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)
      }, executorReference: try boundGitHubExecutorReference(executor),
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
    return (runtime, coordinator, attached, currentProbe, listProbe, store)
  }
}
