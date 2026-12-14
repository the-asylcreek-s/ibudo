import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// Delete on Remote asks first, warns when the branch is the current branch's upstream, and only a
/// confirmed prompt reaches the remote-sync workflow.
@MainActor
final class RuntimeLaunchBootstrapGitRemoteBranchDeleteTests: RuntimeLaunchBootstrapGitContextTestCase {
  func testPromptNamesTheRemoteBranchAndWarnsWhenItIsTheCurrentUpstream() async throws {
    let setup = try await makeSetup()
    defer { setup.cleanUp() }

    let topic = await setup.coordinator.deleteRemoteBranch(
      target: setup.target("topic"), context: setup.context, confirmation: .none)
    guard case .requiresConfirmation(let topicPrompt) = topic else {
      return XCTFail("Expected a confirmation, got \(topic)")
    }
    XCTAssertEqual(topicPrompt.title, "Delete origin/topic from remote?")
    XCTAssertTrue(topicPrompt.destructive)
    XCTAssertFalse(topicPrompt.message.contains("upstream of the current branch"))

    let upstream = await setup.coordinator.deleteRemoteBranch(
      target: setup.target("release"), context: setup.context, confirmation: .none)
    guard case .requiresConfirmation(let upstreamPrompt) = upstream else {
      return XCTFail("Expected a confirmation, got \(upstream)")
    }
    XCTAssertTrue(upstreamPrompt.message.contains("origin/release is the upstream of the current branch main"))
    let recorded = await setup.recorder.actions()
    XCTAssertEqual(recorded, [])
  }

  func testTheRemoteDefaultBranchIsRefusedBeforeAnyPrompt() async throws {
    let setup = try await makeSetup()
    defer { setup.cleanUp() }
    let request = ActionRequest(
      id: "git.delete_remote_branch",
      payload: [
        "repository_id": .string(setup.root),
        "full_ref_name": .string("refs/remotes/origin/main"),
        "object_id": .string(setup.objectID.rawValue),
      ])

    XCTAssertEqual(
      setup.runtime.actionDispatcher.availability(request, context: setup.context),
      .unavailable(GitBranchActionHandlers.remoteDefaultBranch()))
    let result = await setup.coordinator.deleteRemoteBranch(
      target: setup.target("main"), context: setup.context, confirmation: .none)
    XCTAssertEqual(result, .unavailable(GitBranchActionHandlers.remoteDefaultBranch()))
  }

  func testCancelledAndReplayedConfirmationsNeverDispatch() async throws {
    let setup = try await makeSetup()
    defer { setup.cleanUp() }
    let target = setup.target("topic")

    guard
      case .requiresConfirmation(let cancelled) = await setup.coordinator.deleteRemoteBranch(
        target: target, context: setup.context, confirmation: .none)
    else { return XCTFail("Expected a confirmation") }
    setup.runtime.gitFocusedRepoRuntimeStore.cancelBranchDeleteConfirmation(cancelled.id)
    let afterCancel = await setup.coordinator.deleteRemoteBranch(
      target: target, context: setup.context, confirmation: .confirmed(cancelled.id))
    XCTAssertEqual(
      afterCancel, .unavailable(setup.runtime.gitFocusedRepoRuntimeStore.branchConfirmationInvalid()))

    guard
      case .requiresConfirmation(let accepted) = await setup.coordinator.deleteRemoteBranch(
        target: target, context: setup.context, confirmation: .none)
    else { return XCTFail("Expected a confirmation") }
    let first = await setup.coordinator.deleteRemoteBranch(
      target: target, context: setup.context, confirmation: .confirmed(accepted.id))
    XCTAssertEqual(first, .succeeded(ActionDispatchReceipt(actionID: "git.delete_remote_branch")))
    let replay = await setup.coordinator.deleteRemoteBranch(
      target: target, context: setup.context, confirmation: .confirmed(accepted.id))
    XCTAssertEqual(
      replay, .unavailable(setup.runtime.gitFocusedRepoRuntimeStore.branchConfirmationInvalid()))
    await setup.workflow.waitForIdle()
    let recorded = await setup.recorder.actions()
    XCTAssertEqual(recorded.count, 1)
  }

  func testConfirmedDeleteDispatchesTheRemoteSyncAction() async throws {
    let setup = try await makeSetup()
    defer { setup.cleanUp() }

    guard
      case .requiresConfirmation(let prompt) = await setup.coordinator.deleteRemoteBranch(
        target: setup.target("topic"), context: setup.context, confirmation: .none)
    else { return XCTFail("Expected a confirmation") }
    let result = await setup.coordinator.deleteRemoteBranch(
      target: setup.target("topic"), context: setup.context, confirmation: .confirmed(prompt.id))
    await setup.workflow.waitForIdle()

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.delete_remote_branch")))
    let recorded = await setup.recorder.actions()
    XCTAssertEqual(
      recorded,
      [
        .deleteRemoteBranch(
          try GitRemoteName("origin"), try GitFullRef("refs/heads/topic"),
          setup.objectID)
      ])
  }

  private func makeSetup() async throws -> DeleteSetup {
    let repository = try makeGitRepository()
    let remoteDirectory = repository.deletingLastPathComponent()
      .appendingPathComponent("ibudo-git-remote-\(UUID().uuidString).git", isDirectory: true)
    try runGit(
      [
        "-c", "user.name=Ibudo Tests", "-c", "user.email=ibudo-tests@example.invalid",
        "commit", "--allow-empty", "-m", "Initial",
      ], in: repository)
    try runGit(["branch", "-M", "main"], in: repository)
    try runGit(["init", "--bare", remoteDirectory.path], in: repository)
    try runGit(["remote", "add", "origin", remoteDirectory.path], in: repository)
    try runGit(["push", "origin", "main:main", "main:release", "main:topic"], in: repository)
    try runGit(["branch", "--set-upstream-to=origin/release", "main"], in: repository)
    try runGit(["remote", "set-head", "origin", "main"], in: repository)

    let runtime = try makeRuntime(defaultTerminalCWD: repository.path)
    // Remote sync reads the status, which loads while the panel or the palette shows the repository.
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let loaded = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.snapshot?.availability.state == .available
    }
    XCTAssertTrue(loaded)
    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .manual, operationID: nil, slices: [.branch])
    let resolved = try resolvedContext(in: runtime)
    let snapshot = try XCTUnwrap(resolved.snapshot)
    let head = try XCTUnwrap(snapshot.branches.first { $0.fullRefName == "refs/heads/main" })
    let origin = try GitRemoteName("origin")
    let recorder = RemoteSyncActionRecorder()
    let workflow = GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        await recorder.record(action)
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: .succeeded,
          diagnosticCode: "git_remote_succeeded", diagnosticMessage: "Done.",
          localRefreshEffect: nil)
      }, currentGeneration: { _ in resolved.contextGeneration },
      refresh: { _, _ in .acceptedUnchanged })
    let authority = GitRemoteSyncAuthority(
      repositoryID: resolved.repositoryID, contextGeneration: resolved.contextGeneration,
      localFullRef: try GitFullRef("refs/heads/main"), localObjectID: head.objectID,
      configuredRemoteNames: [origin], upstream: nil, preCommandRemoteObservation: nil)
    let coordinator = GitRuntimeCoordinator(
      workspaceStore: runtime.workspaceStore,
      gitFocusedRepoRuntimeStore: runtime.gitFocusedRepoRuntimeStore,
      refreshCoordinator: GitRefreshCoordinator(
        startWatching: { _, _ in fatalError("Unexpected watch") },
        submit: { _, _, _ in }, removeAllDemand: { _ in }),
      runtimeTraceRecorder: runtime.runtimeTraceRecorder,
      activityEventStore: runtime.activityEventStore,
      remoteSyncWorkflowCoordinator: workflow,
      acquireRemoteSyncAuthority: FixedAuthority(authority: authority))
    return DeleteSetup(
      repository: repository, remoteDirectory: remoteDirectory, root: canonicalPath(repository),
      objectID: head.objectID, runtime: runtime, coordinator: coordinator, workflow: workflow,
      recorder: recorder, context: runtime.currentActionContext())
  }
}

@MainActor
private struct DeleteSetup {
  let repository: URL
  let remoteDirectory: URL
  let root: String
  let objectID: GitObjectID
  let runtime: IbudoRuntime
  let coordinator: GitRuntimeCoordinator
  let workflow: GitRemoteSyncWorkflowCoordinator
  let recorder: RemoteSyncActionRecorder
  let context: ActionContextSnapshot

  func target(_ name: String) -> GitRemoteBranchDeleteTarget {
    GitRemoteBranchDeleteTarget(
      repositoryID: GitRepositoryID(root: root), fullRefName: "refs/remotes/origin/\(name)",
      objectID: objectID)
  }

  func cleanUp() {
    try? FileManager.default.removeItem(at: repository)
    try? FileManager.default.removeItem(at: remoteDirectory)
  }
}

private actor RemoteSyncActionRecorder {
  private var recorded: [GitRemoteSyncAction] = []
  func record(_ action: GitRemoteSyncAction) { recorded.append(action) }
  func actions() -> [GitRemoteSyncAction] { recorded }
}

private struct FixedAuthority: GitRemoteSyncAuthorityAcquiring {
  let authority: GitRemoteSyncAuthority

  func acquire(
    repoRoot: String, contextGeneration: Int, requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    authority
  }
}
