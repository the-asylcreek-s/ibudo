import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testBranchModalPresentationRetainsCapturedActionContextSeparatelyFromTarget() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let refresher = RecordingGitRefreshService(
      snapshots: [branchSnapshot(repoRoot: repoRoot)]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let capturedContext = runtime.currentActionContext()
    let target = GitCurrentBranchTarget(
      repositoryID: GitRepositoryID(root: repoRoot),
      fullRefName: "refs/heads/main"
    )

    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.openRenameCurrentBranchModal(
        target: target,
        context: capturedContext
      ),
      .succeeded
    )

    let presentation = try XCTUnwrap(focusedGitModel(in: runtime).branchPresentation)
    XCTAssertEqual(presentation.capturedContext, capturedContext)
    XCTAssertEqual(presentation.workflow, .rename(target))
  }

  func testSelectedTabRoundTripInvalidatesOldBranchAuthorityAndPresentation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstTabID = runtime.workspaceTabStore.selectedTabID
    let oldContext = runtime.currentActionContext()
    let repoRoot = try XCTUnwrap(oldContext.repo?.root)
    let request = ActionRequest(
      id: "git.open_rename_current_branch_modal",
      payload: [
        "repository_id": .string(repoRoot),
        "current_full_ref_name": .string("refs/heads/main"),
      ]
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: oldContext),
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    )
    let firstModel = try focusedGitModel(in: runtime)
    XCTAssertNotNil(firstModel.branchPresentation)

    guard case .created = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected second tab")
    }
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(firstModel.branchPresentation)
    XCTAssertNil(firstModel.branchSubmission)

    XCTAssertEqual(runtime.workspaceTabStore.selectTab(firstTabID), .selected(firstTabID))
    await runtime.reconcileGitFocusedRepoRuntime()
    let returned = await waitUntilGitContext {
      firstModel.state.resolvedContext?.repoRoot == repoRoot
    }
    XCTAssertTrue(returned)
    let freshContext = runtime.currentActionContext()
    XCTAssertNotEqual(
      freshContext.repo?.contextGeneration,
      oldContext.repo?.contextGeneration
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: oldContext),
      .unavailable(GitBranchActionHandlers.staleContext())
    )
    XCTAssertNil(firstModel.branchPresentation)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: freshContext),
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    )
    XCTAssertNotNil(firstModel.branchPresentation)
  }

  func testModalBranchFailureRetainsCapturedTargetSubmittedNameAndScopedFeedback() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = runtime.currentActionContext()
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let presentationTarget = GitCurrentBranchTarget(
      repositoryID: repositoryID,
      fullRefName: "refs/heads/main"
    )
    model.presentBranchWorkflow(.rename(presentationTarget), capturedContext: context)
    let presentation = try XCTUnwrap(model.branchPresentation)
    let submissionTarget = GitBranchWorkflowTarget.rename(
      GitRenameCurrentBranchTarget(
        repositoryID: repositoryID,
        currentFullRefName: "refs/heads/main",
        newName: "trunk"
      ))
    let operationID = GitOperationID("modal-failure")

    model.prepareBranchSubmission(target: submissionTarget, capturedContext: context)
    model.beginBranchOperation(operationID)
    XCTAssertEqual(model.branchPresentation, presentation)
    XCTAssertEqual(model.branchSubmission?.origin, .modal(presentation))
    XCTAssertEqual(model.branchSubmission?.target, submissionTarget)
    XCTAssertEqual(model.branchSubmission?.capturedContext, context)
    XCTAssertEqual(model.branchSubmission?.submittedName, "trunk")

    model.publishBranchFailure(
      operationID: operationID,
      actionID: "git.rename_current_branch",
      diagnosticCode: "git_branch_name_exists",
      message: "Branch already exists."
    )
    model.finishBranchOperation(operationID)

    XCTAssertFalse(model.isBranchMutationPending)
    XCTAssertEqual(model.branchPresentation, presentation)
    XCTAssertEqual(model.branchSubmission?.submittedName, "trunk")
    XCTAssertEqual(model.branchSubmission?.failure?.message, "Branch already exists.")
    XCTAssertEqual(model.branchInlineNotification?.diagnosticCode, "git_branch_name_exists")

    model.cancelBranchPresentation()
    XCTAssertNil(model.branchPresentation)
    XCTAssertNil(model.branchSubmission)
    XCTAssertNil(model.branchInlineNotification)
  }

  func testPickerBranchFailureRetainsOriginAndRejectsUnrelatedFeedback() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = runtime.currentActionContext()
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let target = GitBranchWorkflowTarget.switchLocal(
      GitLocalBranchTarget(
        repositoryID: repositoryID,
        fullRefName: "refs/heads/topic"
      ))
    let operationID = GitOperationID("picker-failure")

    model.prepareBranchSubmission(target: target, capturedContext: context)
    model.beginBranchOperation(operationID)
    model.publishBranchFailure(
      operationID: operationID,
      actionID: "git.switch_branch",
      diagnosticCode: "git_branch_dirty_worktree",
      message: "Working tree is dirty."
    )
    model.publishBranchFailure(
      operationID: GitOperationID("unrelated-repository-operation"),
      actionID: "git.switch_branch",
      diagnosticCode: "unrelated",
      message: "Unrelated failure."
    )
    model.finishBranchOperation(operationID)

    XCTAssertEqual(model.branchSubmission?.origin, .picker)
    XCTAssertEqual(model.branchSubmission?.target, target)
    XCTAssertEqual(model.branchSubmission?.capturedContext, context)
    XCTAssertEqual(model.branchSubmission?.failure?.message, "Working tree is dirty.")
    XCTAssertEqual(model.branchInlineNotification?.diagnosticCode, "git_branch_dirty_worktree")

    model.close()
    XCTAssertNil(model.branchSubmission)
    XCTAssertNil(model.branchInlineNotification)
  }

  func testFailedPickerSubmissionDetachesAcrossRetargetAndDoesNotReappear() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let context = runtime.currentActionContext()
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let target = GitBranchWorkflowTarget.switchLocal(
      GitLocalBranchTarget(
        repositoryID: repositoryID,
        fullRefName: "refs/heads/topic"
      ))
    let operationID = GitOperationID("retarget-failed-picker")
    model.prepareBranchSubmission(target: target, capturedContext: context)
    model.beginBranchOperation(operationID)
    model.publishBranchFailure(
      operationID: operationID,
      actionID: "git.switch_branch",
      diagnosticCode: "git_branch_dirty_worktree",
      message: "Working tree is dirty."
    )
    model.finishBranchOperation(operationID)
    XCTAssertNotNil(model.branchSubmission)

    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let retargeted = await waitUntilGitContext {
      model.state.resolvedContext?.repoRoot == canonicalPath(secondRepo)
    }
    XCTAssertTrue(retargeted)
    XCTAssertNil(model.branchSubmission)
    XCTAssertNil(model.branchInlineNotification)

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let returned = await waitUntilGitContext {
      model.state.resolvedContext?.repoRoot == canonicalPath(firstRepo)
    }
    XCTAssertTrue(returned)
    XCTAssertNil(model.branchSubmission)
    XCTAssertNil(model.branchInlineNotification)
  }

  func testRenameCommandFailureRestoresOriginatingModalSubmission() async throws {
    let repo = try makeGitRepository()
    let heads = repo.appendingPathComponent(".git/refs/heads")
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: heads.path)
      try? FileManager.default.removeItem(at: repo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = runtime.currentActionContext()
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let current = GitCurrentBranchTarget(
      repositoryID: repositoryID,
      fullRefName: "refs/heads/main"
    )
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.openRenameCurrentBranchModal(
        target: current,
        context: context
      ),
      .succeeded
    )
    let presentation = try XCTUnwrap(focusedGitModel(in: runtime).branchPresentation)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: heads.path)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.rename_current_branch",
        payload: [
          "repository_id": .string(repositoryID.root),
          "current_full_ref_name": .string(current.fullRefName),
          "new_name": .string("trunk"),
        ]
      ),
      context: context
    )

    guard case .failed = result else {
      return XCTFail("Expected rename command failure, got \(result)")
    }
    let model = try focusedGitModel(in: runtime)
    XCTAssertEqual(model.branchPresentation, presentation)
    XCTAssertEqual(model.branchSubmission?.origin, .modal(presentation))
    XCTAssertEqual(model.branchSubmission?.capturedContext, context)
    XCTAssertEqual(model.branchSubmission?.submittedName, "trunk")
    XCTAssertNotNil(model.branchSubmission?.failure)
  }

  func testRejectedModalSubmissionsRetainInputFeedbackWithoutClaimingQueue() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let snapshot = branchSnapshot(
      repoRoot: repoRoot,
      branches: branchEntries(occupiedPath: "/worktrees/occupied")
    )
    let refresher = RecordingGitRefreshService(snapshots: [snapshot, snapshot])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let model = try focusedGitModel(in: runtime)
    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let repositoryID = GitRepositoryID(root: repoRoot)
    let openRequest = ActionRequest(
      id: "git.open_rename_current_branch_modal",
      payload: [
        "repository_id": .string(repoRoot),
        "current_full_ref_name": .string("refs/heads/main"),
      ]
    )

    func renameRequest(_ name: String) -> ActionRequest {
      ActionRequest(
        id: "git.rename_current_branch",
        payload: [
          "repository_id": .string(repoRoot),
          "current_full_ref_name": .string("refs/heads/main"),
          "new_name": .string(name),
        ]
      )
    }

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(openRequest, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: openRequest.id))
    )
    let invalidResult = try await runtime.actionDispatcher.dispatchAsync(
      renameRequest("topic..next"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      unavailableDiagnosticCode(invalidResult),
      GitBranchActionHandlers.invalidExplicitName().diagnosticCode
    )
    XCTAssertEqual(model.branchSubmission?.submittedName, "topic..next")
    XCTAssertEqual(
      model.branchSubmission?.failure?.diagnosticCode,
      GitBranchActionHandlers.invalidExplicitName().diagnosticCode
    )
    XCTAssertNotNil(model.branchPresentation)
    XCTAssertFalse(coordinator.isPending(repositoryID))

    model.cancelBranchPresentation()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(openRequest, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: openRequest.id))
    )
    let collisionResult = try await runtime.actionDispatcher.dispatchAsync(
      renameRequest("topic"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      unavailableDiagnosticCode(collisionResult),
      GitBranchActionHandlers.nameCollision().diagnosticCode
    )
    XCTAssertEqual(model.branchSubmission?.submittedName, "topic")
    XCTAssertNotNil(model.branchPresentation)
    XCTAssertFalse(coordinator.isPending(repositoryID))

    let retainedFailure = model.branchSubmission?.failure
    model.publishBranchFailure(
      operationID: GitOperationID("unrelated-repository-operation"),
      actionID: "git.rename_current_branch",
      diagnosticCode: "unrelated",
      message: "Unrelated failure."
    )
    XCTAssertEqual(model.branchSubmission?.failure, retainedFailure)

    model.cancelBranchPresentation()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(openRequest, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: openRequest.id))
    )
    let pendingOperationID = GitOperationID("modal-pending")
    XCTAssertTrue(coordinator.claim(repositoryID, operationID: pendingOperationID))
    let pendingResult = try await runtime.actionDispatcher.dispatchAsync(
      renameRequest("trunk"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      unavailableDiagnosticCode(pendingResult),
      GitBranchActionHandlers.mutationPending().diagnosticCode
    )
    XCTAssertEqual(model.branchSubmission?.submittedName, "trunk")
    XCTAssertNotNil(model.branchPresentation)
    XCTAssertEqual(coordinator.operationID(for: repositoryID), pendingOperationID)
    coordinator.release(repositoryID, operationID: pendingOperationID)
  }

  func testConfirmedDeleteConsumesBindingBeforePendingAvailabilityRejection() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try prepareCommittedTopicBranch(in: repo)
    let repoRoot = canonicalPath(repo)
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .manual,
      operationID: nil,
      slices: [.branch]
    )

    let topic = try XCTUnwrap(
      focusedGitModel(in: runtime).state.resolvedContext?.snapshot?.branches.first {
        $0.fullRefName == "refs/heads/topic"
      }
    )
    let request = ActionRequest(
      id: "git.delete_branch",
      payload: [
        "repository_id": .string(repoRoot),
        "full_ref_name": .string(topic.fullRefName),
        "object_id": .string(topic.objectID.rawValue),
      ]
    )
    let initial = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let prompt) = initial else {
      return XCTFail("Expected dynamic delete confirmation, got \(initial)")
    }

    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let repositoryID = GitRepositoryID(root: repoRoot)
    let pendingOperationID = GitOperationID("delete-confirmation-race")
    XCTAssertTrue(coordinator.claim(repositoryID, operationID: pendingOperationID))
    let rejected = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(prompt.id)
    )
    XCTAssertEqual(
      unavailableDiagnosticCode(rejected),
      GitBranchActionHandlers.mutationPending().diagnosticCode
    )
    coordinator.release(repositoryID, operationID: pendingOperationID)

    let replay = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(prompt.id)
    )
    XCTAssertEqual(unavailableDiagnosticCode(replay), "git_branch_confirmation_invalid")
    XCTAssertTrue(
      try focusedGitModel(in: runtime).state.resolvedContext?.snapshot?.branches.contains {
        $0.fullRefName == "refs/heads/topic"
      } == true
    )
  }

  func testBranchOwnershipSurvivesRemovedTabAndReprojectsIntoNewModel() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    await runtime.reconcileGitFocusedRepoRuntime()

    let model = try focusedGitModel(in: runtime)
    let firstContext = try resolvedContext(in: runtime)
    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let operationID = GitOperationID("branch-retarget")
    XCTAssertTrue(coordinator.claim(firstContext.repositoryID, operationID: operationID))
    model.beginBranchOperation(operationID)
    model.presentBranchWorkflow(
      .rename(
        GitCurrentBranchTarget(
          repositoryID: firstContext.repositoryID,
          fullRefName: "refs/heads/main"
        )),
      capturedContext: runtime.currentActionContext()
    )

    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let retargeted = await waitUntilGitContext {
      model.state.resolvedContext?.repoRoot == canonicalPath(secondRepo)
    }

    XCTAssertTrue(retargeted)
    XCTAssertFalse(model.isBranchMutationPending)
    XCTAssertNil(model.branchPresentation)
    XCTAssertTrue(coordinator.isPending(firstContext.repositoryID))

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let returned = await waitUntilGitContext {
      model.state.resolvedContext?.repoRoot == canonicalPath(firstRepo)
        && model.isBranchMutationPending
    }

    XCTAssertTrue(returned)
    XCTAssertTrue(model.isBranchMutationPending)
    XCTAssertNil(model.branchPresentation)

    let removedTabID = runtime.workspaceTabStore.selectedTabID
    guard case .created(let newTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected a replacement tab")
    }
    XCTAssertEqual(
      runtime.workspaceTabStore.closeTab(removedTabID),
      .closed(selectedTabID: newTabID)
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let reprojected = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: removedTabID) == nil
        && runtime.gitFocusedRepoRuntimeStore.model(for: newTabID)?
          .state.resolvedContext?.repoRoot == canonicalPath(firstRepo)
        && runtime.gitFocusedRepoRuntimeStore.model(for: newTabID)?
          .isBranchMutationPending == true
    }

    XCTAssertTrue(reprojected)
    XCTAssertFalse(model.isBranchMutationPending)
    XCTAssertNil(model.branchPresentation)
    XCTAssertTrue(coordinator.isPending(firstContext.repositoryID))
    let replacementModel = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: newTabID)
    )
    XCTAssertFalse(replacementModel === model)
    XCTAssertNil(replacementModel.branchPresentation)
    coordinator.release(firstContext.repositoryID, operationID: operationID)
    replacementModel.finishBranchOperation(operationID)
    XCTAssertFalse(coordinator.isPending(firstContext.repositoryID))
    coordinator.release(firstContext.repositoryID, operationID: operationID)
    XCTAssertFalse(coordinator.isPending(firstContext.repositoryID))
  }

  func testApplicationTerminationDetachesBranchRuntimeWithoutReleasingOperation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let tabID = runtime.workspaceTabStore.selectedTabID
    let model = try focusedGitModel(in: runtime)
    let context = try resolvedContext(in: runtime)
    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let operationID = GitOperationID("branch-shutdown")
    XCTAssertTrue(coordinator.claim(context.repositoryID, operationID: operationID))
    model.beginBranchOperation(operationID)
    model.presentBranchWorkflow(
      .rename(
        GitCurrentBranchTarget(
          repositoryID: context.repositoryID,
          fullRefName: "refs/heads/main"
        )),
      capturedContext: runtime.currentActionContext()
    )

    await runtime.applicationWillTerminate().value

    XCTAssertNil(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
    XCTAssertNil(runtime.gitFocusedRepoRuntimeStore.followedWorkspaceTabID)
    XCTAssertFalse(model.isBranchMutationPending)
    XCTAssertNil(model.branchPresentation)
    XCTAssertTrue(coordinator.isPending(context.repositoryID))
    coordinator.release(context.repositoryID, operationID: operationID)
  }

  func testBranchOwnershipReleaseIgnoresStaleTerminalCompletion() throws {
    let queue = GitOperationQueue()
    let coordinator = GitBranchWorkflowCoordinator(
      mutationService: GitRepositoryMutationService(operationQueue: queue)
    )
    let repositoryID = GitRepositoryID(root: "/tmp/branch-release")
    let first = GitOperationID("first")
    let second = GitOperationID("second")

    XCTAssertTrue(coordinator.claim(repositoryID, operationID: first))
    coordinator.release(repositoryID, operationID: first)
    XCTAssertTrue(coordinator.claim(repositoryID, operationID: second))

    coordinator.release(repositoryID, operationID: first)
    XCTAssertEqual(coordinator.operationID(for: repositoryID), second)

    coordinator.release(repositoryID, operationID: second)
    XCTAssertFalse(coordinator.isPending(repositoryID))
  }

  func testDeleteConfirmationCancelMismatchAndReplayConsumeAuthority() throws {
    let coordinator = GitBranchWorkflowCoordinator(
      mutationService: GitRepositoryMutationService(operationQueue: GitOperationQueue())
    )
    let repositoryID = GitRepositoryID(root: "/tmp/delete-confirmation")
    let target = GitLocalBranchDeleteTarget(
      repositoryID: repositoryID,
      fullRefName: "refs/heads/topic",
      objectID: try GitObjectID(String(repeating: "4", count: 40))
    )
    let actionID: ActionID = "git.delete_branch"
    let tabID: WorkspaceTabID = "tab-1"

    let cancelled = coordinator.issueDeleteConfirmation(
      target: target,
      actionID: actionID,
      workspaceTabID: tabID,
      contextGeneration: 7
    )
    coordinator.cancelDeleteConfirmation(cancelled.id)
    XCTAssertFalse(
      coordinator.consumeDeleteConfirmation(
        cancelled.id,
        target: target,
        actionID: actionID,
        workspaceTabID: tabID,
        contextGeneration: 7
      )
    )

    let mismatched = coordinator.issueDeleteConfirmation(
      target: target,
      actionID: actionID,
      workspaceTabID: tabID,
      contextGeneration: 7
    )
    XCTAssertFalse(
      coordinator.consumeDeleteConfirmation(
        mismatched.id,
        target: GitLocalBranchDeleteTarget(
          repositoryID: repositoryID,
          fullRefName: target.fullRefName,
          objectID: try GitObjectID(String(repeating: "5", count: 40))
        ),
        actionID: actionID,
        workspaceTabID: tabID,
        contextGeneration: 7
      )
    )
    XCTAssertFalse(
      coordinator.consumeDeleteConfirmation(
        mismatched.id,
        target: target,
        actionID: actionID,
        workspaceTabID: tabID,
        contextGeneration: 7
      )
    )

    let accepted = coordinator.issueDeleteConfirmation(
      target: target,
      actionID: actionID,
      workspaceTabID: tabID,
      contextGeneration: 7
    )
    XCTAssertTrue(
      coordinator.consumeDeleteConfirmation(
        accepted.id,
        target: target,
        actionID: actionID,
        workspaceTabID: tabID,
        contextGeneration: 7
      )
    )
    XCTAssertFalse(
      coordinator.consumeDeleteConfirmation(
        accepted.id,
        target: target,
        actionID: actionID,
        workspaceTabID: tabID,
        contextGeneration: 7
      )
    )
  }

  func testCommandStartedBranchFailureStillRunsFullRefreshFanOut() async throws {
    let repo = try makeGitRepository()
    try prepareCommittedTopicBranch(in: repo)
    let heads = repo.appendingPathComponent(".git/refs/heads")
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: heads.path)
      try? FileManager.default.removeItem(at: repo)
    }
    let repoRoot = canonicalPath(repo)
    let snapshot = branchSnapshot(repoRoot: repoRoot)
    let refresher = RecordingGitRefreshService(snapshots: [snapshot, snapshot])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: heads.path)
    let context = runtime.currentActionContext()

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.create_branch",
        payload: [
          "repository_id": .string(repoRoot),
          "name": .string("blocked-topic"),
        ]
      ),
      context: context
    )

    guard case .failed = result else {
      return XCTFail("Expected command-started branch failure, got \(result)")
    }
    let requestedSlices = await refresher.requestedSlices()
    XCTAssertEqual(requestedSlices.last, [.branch, .workingTree, .history])
    XCTAssertEqual(runtime.currentActionContext().repo?.branch, "main")
    let submission = try XCTUnwrap(focusedGitModel(in: runtime).branchSubmission)
    XCTAssertEqual(submission.origin, .picker)
    XCTAssertEqual(submission.capturedContext, context)
    XCTAssertEqual(submission.submittedName, "blocked-topic")
    XCTAssertNotNil(submission.failure)
  }

  func testRefreshRejectedAfterSuccessfulBranchCommandKeepsMutationSuccessEvidence()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let snapshot = branchSnapshot(repoRoot: repoRoot)
    let refresher = RecordingGitRefreshService(snapshots: [snapshot, snapshot, snapshot])
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.create_branch",
        payload: [
          "repository_id": .string(repoRoot),
          "name": .string("private-topic"),
        ]
      ),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.create_branch")))
    XCTAssertEqual(
      try String(contentsOf: repo.appendingPathComponent(".git/HEAD"), encoding: .utf8),
      "ref: refs/heads/private-topic\n"
    )
    let model = try focusedGitModel(in: runtime)
    XCTAssertNil(model.branchSubmission)
    XCTAssertNil(model.branchPresentation)
    XCTAssertEqual(
      model.branchInlineNotification?.diagnosticCode,
      "git_refresh_not_accepted"
    )
    let activity = try XCTUnwrap(
      runtime.activityEventStore.recent(limit: 20).first {
        $0.draft.eventType == "git.create_branch.succeeded"
      }
    )
    XCTAssertEqual(activity.draft.status, .succeeded)
    XCTAssertEqual(activity.draft.metadata["display_name"], .string("private-topic"))
    XCTAssertNil(activity.draft.diagnosticCode)
    let operationTrace = try XCTUnwrap(
      traceLines.lines.last { $0.contains("\"name\":\"git.branch.operation\"") }
    )
    XCTAssertTrue(operationTrace.contains("\"action.id\":\"git.create_branch\""))
    XCTAssertTrue(operationTrace.contains("\"operation.id\":"))
    XCTAssertTrue(operationTrace.contains("\"result\":\"succeeded\""))
    XCTAssertTrue(operationTrace.contains("\"diagnostic.code\":\"git_refresh_not_accepted\""))
    XCTAssertTrue(operationTrace.contains("\"refresh.slices\":\"branch,history,working_tree\""))
    XCTAssertFalse(operationTrace.contains(repoRoot))
    XCTAssertFalse(operationTrace.contains("private-topic"))
  }

  func testBranchAvailabilityDistinguishesCurrentOtherWorktreePendingAndDetached() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let occupiedPath = "/worktrees/topic"
    let branches = branchEntries(occupiedPath: occupiedPath)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        branchSnapshot(repoRoot: repoRoot, branches: branches),
        branchSnapshot(repoRoot: repoRoot, branches: branches, detached: true),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    var context = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        branchRequest("git.switch_branch", repoRoot: repoRoot, ref: "refs/heads/main"),
        context: context
      ).diagnosticCode,
      GitBranchActionHandlers.currentBranch().diagnosticCode
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        branchRequest("git.switch_branch", repoRoot: repoRoot, ref: "refs/heads/occupied"),
        context: context
      ).diagnosticCode,
      GitBranchActionHandlers.otherWorktree().diagnosticCode
    )

    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let operationID = GitOperationID("availability-pending")
    XCTAssertTrue(coordinator.claim(GitRepositoryID(root: repoRoot), operationID: operationID))
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        branchRequest("git.switch_branch", repoRoot: repoRoot, ref: "refs/heads/topic"),
        context: context
      ).diagnosticCode,
      GitBranchActionHandlers.mutationPending().diagnosticCode
    )
    coordinator.release(GitRepositoryID(root: repoRoot), operationID: operationID)

    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .automatic,
      operationID: nil,
      slices: [.branch]
    )
    context = runtime.currentActionContext()
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "git.rename_current_branch",
          payload: [
            "repository_id": .string(repoRoot),
            "current_full_ref_name": .string("refs/heads/main"),
            "new_name": .string("trunk"),
          ]
        ),
        context: context
      ).diagnosticCode,
      GitBranchActionHandlers.detachedHead().diagnosticCode
    )
  }

  func testBranchAvailabilityRejectsSSHContextAsRemoteGit() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      )
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        branchRequest(
          "git.switch_branch",
          repoRoot: canonicalPath(repo),
          ref: "refs/heads/main"
        ),
        context: runtime.currentActionContext()
      ).diagnosticCode,
      GitBranchActionHandlers.remoteGitUnavailable().diagnosticCode
    )
  }
}

private func branchSnapshot(
  repoRoot: String,
  branches: [GitBranchEntry]? = nil,
  detached: Bool = false,
  currentName: String = "main"
) -> GitRepositorySnapshot {
  GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: repoRoot),
    displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
    branch: GitBranchSnapshot(
      currentName: detached ? nil : currentName,
      isDetached: detached,
      detachedHeadOID: detached ? String(repeating: "9", count: 40) : nil
    ),
    branches: branches ?? [
      GitBranchEntry(
        fullRefName: "refs/heads/main",
        displayName: "main",
        kind: .local,
        objectID: try! GitObjectID(String(repeating: "1", count: 40)),
        isCurrent: true
      )
    ],
    workingTree: GitWorkingTreeSnapshot(statusBuckets: [], changedFiles: []),
    availability: GitRepositoryAvailability(state: .available)
  )
}

private func branchEntries(occupiedPath: String) -> [GitBranchEntry] {
  [
    GitBranchEntry(
      fullRefName: "refs/heads/main",
      displayName: "main",
      kind: .local,
      objectID: try! GitObjectID(String(repeating: "1", count: 40)),
      isCurrent: true
    ),
    GitBranchEntry(
      fullRefName: "refs/heads/topic",
      displayName: "topic",
      kind: .local,
      objectID: try! GitObjectID(String(repeating: "2", count: 40))
    ),
    GitBranchEntry(
      fullRefName: "refs/heads/occupied",
      displayName: "occupied",
      kind: .local,
      objectID: try! GitObjectID(String(repeating: "3", count: 40)),
      checkedOutWorktreePath: occupiedPath
    ),
  ]
}

private func branchRequest(
  _ actionID: ActionID,
  repoRoot: String,
  ref: String
) -> ActionRequest {
  ActionRequest(
    id: actionID,
    payload: [
      "repository_id": .string(repoRoot),
      "full_ref_name": .string(ref),
    ]
  )
}

private func unavailableDiagnosticCode(_ result: ActionDispatchResult) -> String? {
  guard case .unavailable(let unavailable) = result else { return nil }
  return unavailable.diagnosticCode
}

private func prepareCommittedTopicBranch(in repository: URL) throws {
  try runBranchTestGit(
    [
      "-c", "user.name=Ibudo Tests",
      "-c", "user.email=ibudo-tests@example.invalid",
      "commit", "--allow-empty", "-m", "Initial",
    ],
    in: repository
  )
  try runBranchTestGit(["branch", "topic"], in: repository)
}

private func runBranchTestGit(_ arguments: [String], in repository: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git"] + arguments
  process.currentDirectoryURL = repository
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    let message =
      String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitBranchTests",
      code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: message]
    )
  }
}

extension ActionAvailability {
  fileprivate var diagnosticCode: String? {
    switch self {
    case .available:
      nil
    case .unavailable(let unavailable), .hidden(let unavailable):
      unavailable.diagnosticCode
    }
  }
}
