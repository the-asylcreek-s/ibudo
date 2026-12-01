import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
private struct CreatePresentationFixture {
  let production: GitHubProductionWorkflowCoordinator
  let authority: GitHubWorkflowCoordinator.WorkflowAuthority
  let targetID: String
  let actionContext: ActionContextSnapshot
  let gitRunner: GitHubPresentationRefreshGitRunner

  /// Stands in for the coordinator's loading step: it prepares the fixture's authority.
  var invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation {
    .init(
      targetID: targetID, binding: authority.binding, localFullRef: authority.localFullRef,
      context: actionContext, prepare: { [authority] in .ready(authority) })
  }

  var state: GitHubCreatePullRequestFormState? {
    production.modalCoordinator.createStateForTesting
  }
}

extension RuntimeLaunchBootstrapGitHubTests {
  func testCreatePresentationOpensBareThenLoadsRemotesAndSuggestion() async throws {
    try await withCreatePresentationFixture(syncedRemotes: true) { fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      while fixture.production.modalCoordinator.windowForTesting == nil { await Task.yield() }
      let state = try XCTUnwrap(fixture.state)
      XCTAssertEqual(state.presentation.repositoryTitle, "owner/repository")
      XCTAssertEqual(state.presentation.defaultBaseRefName, "")
      XCTAssertTrue(state.baseBranches.isEmpty)
      XCTAssertTrue(state.presentation.remoteNames.isEmpty)
      while state.isLoading { await Task.yield() }
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      XCTAssertEqual(state.presentation.remoteNames, ["team"])
      XCTAssertFalse(state.showsRemotePicker)
      XCTAssertEqual(state.presentation.defaultBaseRefName, "main")
      XCTAssertEqual(state.remoteName, "team")
      XCTAssertEqual(state.title, "Feature title")
      XCTAssertEqual(state.body, "Detailed body")

      state.title = "Exact title"
      fixture.production.modalCoordinator.createFormDidChange()
      await fixture.gitRunner.resumeRefresh()
      while state.submitTitle != "Create PR" { await Task.yield() }
      XCTAssertTrue(state.canSubmit)
      fixture.production.modalCoordinator.cancelForTesting()
      while !fixture.production.presentationTasks.isEmpty { await Task.yield() }
    }
  }

  func testCreatePresentationOpensBeforeRemotesAreResolved() async throws {
    try await withCreatePresentationFixture(syncedRemotes: false, pausesRemoteListing: true) {
      fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      while fixture.production.modalCoordinator.windowForTesting == nil { await Task.yield() }
      while await !fixture.gitRunner.isWaitingForRemoteListing() { await Task.yield() }
      let state = try XCTUnwrap(fixture.state)
      XCTAssertTrue(state.isLoading)
      XCTAssertTrue(state.presentation.remoteNames.isEmpty)
      XCTAssertTrue(state.baseBranches.isEmpty)
      XCTAssertFalse(state.canSubmit)

      state.title = "Typed while loading"
      await fixture.gitRunner.resumeRemoteListing()
      while state.isLoading { await Task.yield() }
      XCTAssertEqual(state.presentation.remoteNames, ["team"])
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      XCTAssertEqual(state.remoteName, "team")
      XCTAssertEqual(state.title, "Typed while loading")
      XCTAssertEqual(
        fixture.production.createSessions.values.first?.remoteRepositories.keys.sorted(), ["team"])
      fixture.production.modalCoordinator.cancelForTesting()
      await fixture.gitRunner.resumeRefresh()
      while !fixture.production.presentationTasks.isEmpty { await Task.yield() }
    }
  }

  func testCreatePresentationShowsLoadFailureWhenNoDefaultBaseExists() async throws {
    try await withCreatePresentationFixture(syncedRemotes: false, hasRemoteBranch: false) {
      fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      while fixture.production.modalCoordinator.windowForTesting == nil { await Task.yield() }
      let state = try XCTUnwrap(fixture.state)
      while state.isLoading { await Task.yield() }
      XCTAssertTrue(state.feedback?.contains("remote-tracking main") == true)
      XCTAssertFalse(state.canSubmit)
      fixture.production.modalCoordinator.cancelForTesting()
      while !fixture.production.presentationTasks.isEmpty { await Task.yield() }
    }
  }

  func testCreatePresentationReportsMissingBranchesAfterOpeningWithoutResolvingRemotes() async throws {
    try await withCreatePresentationFixture(syncedRemotes: false, hasBranches: false) { fixture in
      fixture.production.createBranchWait = .milliseconds(100)
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      while fixture.production.modalCoordinator.windowForTesting == nil { await Task.yield() }
      let state = try XCTUnwrap(fixture.state)
      while state.isLoading { await Task.yield() }

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createLoadFailedMessage)
      XCTAssertFalse(state.canSubmit)
      XCTAssertTrue(fixture.production.createSessions.isEmpty)
      let gitRequests = await fixture.gitRunner.requestCount()
      XCTAssertEqual(gitRequests, 0)
      fixture.production.modalCoordinator.cancelForTesting()
      while !fixture.production.presentationTasks.isEmpty { await Task.yield() }
    }
  }

  private func withCreatePresentationFixture(
    syncedRemotes: Bool, pausesRemoteListing: Bool = false, hasBranches: Bool = true,
    hasRemoteBranch: Bool = true,
    _ body: @MainActor (CreatePresentationFixture) async throws -> Void
  ) async throws {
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
    var options: [String: GitHubWorkflowCoordinator.CreatePresentationOption] = [:]
    if syncedRemotes {
      let remote = GitHubCreateRemoteObservation(
        remoteName: "team", repositoryID: repositoryID,
        remoteTrackingFullRef: "refs/remotes/team/main", objectID: nil)
      options["team"] = .init(
        input: try GitHubCreatePolicyInput(
          localRepositoryID: prepared.binding.localRepositoryID,
          contextGeneration: prepared.binding.contextGeneration,
          localFullRef: prepared.query.localFullRef,
          localHeadObjectID: prepared.query.localHeadObjectID,
          baseRepositoryID: repositoryID, baseRefName: "main",
          headRepositoryID: repositoryID, headFullRef: prepared.query.head.fullRef,
          existingPullRequest: false, upstream: nil, selectedRemote: remote),
        liveHead: try GitHubCreateHeadObservation(
          repositoryID: repositoryID, fullRef: prepared.query.head.fullRef,
          objectID: nil, ownerKind: .user, ownerLogin: "owner"))
    }
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: prepared.binding, currentQuery: nil, pullRequest: nil,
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
      publishedUpstream: nil, createPresentationOptions: options)
    let gitRunner = GitHubPresentationRefreshGitRunner(
      fullRef: prepared.query.localFullRef, objectID: prepared.query.localHeadObjectID,
      pausesRemoteListing: pausesRemoteListing)
    let production = GitHubProductionWorkflowCoordinator(
      executor: runner, gitRunner: gitRunner,
      operationQueue: runtime.gitOperationQueue,
      operationCoordinator: runtime.gitHubOperationCoordinator,
      runCleanup: runtime.gitHubRunCleanup,
      focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      runtimeProvider: { runtime })
    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
    if hasBranches {
      var branches = [
        GitBranchEntry(
          fullRefName: "refs/heads/topic", displayName: "topic", kind: .local,
          objectID: prepared.query.localHeadObjectID, isCurrent: true)
      ]
      if hasRemoteBranch {
        branches.append(
          GitBranchEntry(
            fullRefName: "refs/remotes/team/main", displayName: "main", kind: .remoteTracking,
            objectID: try GitObjectID(String(repeating: "a", count: 40)), remoteName: "team"))
      }
      model.branchPaletteValue = GitBranchPaletteValue(
        workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID, repositoryID: context.repositoryID,
        repoRoot: context.repositoryID.root, contextGeneration: context.contextGeneration,
        branches: branches, acceptedBranchValueAt: Date())
    } else {
      model.branchPaletteValue = GitBranchPaletteValue()
    }
    try await body(
      CreatePresentationFixture(
        production: production, authority: authority, targetID: prepared.targetID,
        actionContext: actionContext, gitRunner: gitRunner))
  }
}
