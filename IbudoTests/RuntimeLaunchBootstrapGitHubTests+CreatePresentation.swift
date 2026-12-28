import AppKit
import Foundation
import IbudoCommands
import IbudoCore
@testable import IbudoServices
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

  func abandon() async {
    production.modalCoordinator.cancelForTesting()
    await gitRunner.resumeRefresh()
    await gitRunner.resumeRemoteListing()
    try? await waitForGitTest("presentation tasks to drain") {
      production.presentationTasks.isEmpty
    }
  }

  /// Waits for the post-load validation to publish the submit title, reporting the sheet and runner
  /// state if it never does.
  func waitForSubmitTitle(
    _ expected: String, state: GitHubCreatePullRequestFormState,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    do {
      try await waitForGitTest("create submit title", file: file, line: line) {
        state.submitTitle == expected
      }
    } catch {
      let requests = await gitRunner.requestCount()
      let parked = await gitRunner.refreshIsParked()
      XCTFail(
        "submitTitle=\(state.submitTitle) isLoading=\(state.isLoading) "
          + "canSubmit=\(state.canSubmit) gitRequests=\(requests) refreshParked=\(parked)",
        file: file, line: line)
      throw error
    }
  }
}

extension RuntimeLaunchBootstrapGitHubTests {
  func testCreatePresentationOpensBareThenLoadsRemotesAndSuggestion() async throws {
    try await withCreatePresentationFixture { fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      let state = try XCTUnwrap(fixture.state)
      XCTAssertEqual(state.presentation.repositoryTitle, "owner/repository")
      XCTAssertEqual(state.presentation.defaultBaseRefName, "")
      XCTAssertTrue(state.baseBranches.isEmpty)
      XCTAssertTrue(state.presentation.remoteNames.isEmpty)
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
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
      try await fixture.waitForSubmitTitle("Create PR", state: state)
      XCTAssertTrue(state.canSubmit)
      fixture.production.modalCoordinator.cancelForTesting()
      try await waitForGitTest("presentation tasks to drain") {
        fixture.production.presentationTasks.isEmpty
      }
    }
  }

  func testCreateIsOfferedOnlyWhenThePushReachesTheRepository() async throws {
    let addresses = [
      "git@github.com:owner/repository.git": nil,
      "/elsewhere.git": "team does not push to owner/repository. Push the branch there first.",
    ]
    for (address, feedback) in addresses {
      try await withCreatePresentationFixture(unpublishedPushAddress: address) { fixture in
        XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
        try await waitForGitTest("create sheet to open") {
          fixture.production.modalCoordinator.windowForTesting != nil
        }
        let state = try XCTUnwrap(fixture.state)
        try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
        await fixture.gitRunner.resumeRefresh()
        try await waitForGitTest("create sheet to check the push address") {
          state.feedback != nil || state.submitTitle == "Publish & Create PR"
        }
        XCTAssertEqual(state.feedback, feedback)
        XCTAssertEqual(state.canSubmit, feedback == nil)
        await fixture.abandon()
      }
    }
  }

  func testCreateIsOfferedWhenTheRemoteUsesAnSSHAliasForGitHub() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let ssh = directory.appendingPathComponent("ssh")
    try Data("#!/bin/sh\necho 'hostname github.com'\n".utf8).write(to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
    GitHubEnvironmentScope.defaultEnvironmentResolver = NoOpGitHubTestEnvironment(
      values: ["PATH": directory.path])

    try await withCreatePresentationFixture(address: "git@github-work:owner/repository.git") {
      fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      let state = try XCTUnwrap(fixture.state)
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
      await fixture.gitRunner.resumeRefresh()
      try await waitForGitTest("create sheet to check the remote") {
        state.feedback != nil || state.canSubmit
      }
      XCTAssertNil(state.feedback)
      XCTAssertTrue(state.canSubmit)
      await fixture.abandon()
    }
  }

  func testCreateIsOfferedFromAForkWhoseOwnerWasRenamed() async throws {
    try await withCreatePresentationFixture(
      unpublishedPushAddress: "git@github.com:owner/repository.git",
      fork: ("fork-before/repository", "fork-now/repository")
    ) { fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      let state = try XCTUnwrap(fixture.state)
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
      await fixture.gitRunner.resumeRefresh()
      state.remoteName = "fork"
      try await waitForGitTest("create sheet to check the fork") {
        state.feedback != nil || state.canSubmit
      }
      XCTAssertNil(state.feedback)
      XCTAssertTrue(state.canSubmit)
      let capture = fixture.production.createSessions.values.first?.validation?.capture
      XCTAssertEqual(capture?.headRepositoryID.nameWithOwner, "fork-now/repository")
      await fixture.abandon()
    }
  }

  func testCreatePresentationOpensBeforeRemotesAreResolved() async throws {
    try await withCreatePresentationFixture(pausesRemoteListing: true) {
      fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      try await fixture.gitRunner.waitUntilWaitingForRemoteListing()
      let state = try XCTUnwrap(fixture.state)
      XCTAssertTrue(state.isLoading)
      XCTAssertTrue(state.presentation.remoteNames.isEmpty)
      XCTAssertTrue(state.baseBranches.isEmpty)
      XCTAssertFalse(state.canSubmit)

      state.title = "Typed while loading"
      await fixture.gitRunner.resumeRemoteListing()
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
      XCTAssertEqual(state.presentation.remoteNames, ["team"])
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      XCTAssertEqual(state.remoteName, "team")
      XCTAssertEqual(state.title, "Typed while loading")
      XCTAssertEqual(
        fixture.production.createSessions.values.first?.remoteRepositories.keys.sorted(), ["team"])
      fixture.production.modalCoordinator.cancelForTesting()
      await fixture.gitRunner.resumeRefresh()
      try await waitForGitTest("presentation tasks to drain") {
        fixture.production.presentationTasks.isEmpty
      }
    }
  }

  func testCreatePresentationShowsLoadFailureWhenNoDefaultBaseExists() async throws {
    try await withCreatePresentationFixture(hasRemoteBranch: false) {
      fixture in
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      let state = try XCTUnwrap(fixture.state)
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }
      XCTAssertTrue(state.feedback?.contains("remote-tracking main") == true)
      XCTAssertFalse(state.canSubmit)
      fixture.production.modalCoordinator.cancelForTesting()
      try await waitForGitTest("presentation tasks to drain") {
        fixture.production.presentationTasks.isEmpty
      }
    }
  }

  func testCreatePresentationReportsMissingBranchesAfterOpeningWithoutResolvingRemotes() async throws {
    try await withCreatePresentationFixture(hasBranches: false) { fixture in
      fixture.production.createBranchWait = .milliseconds(100)
      XCTAssertEqual(fixture.production.openCreate(fixture.invocation), .succeeded)
      try await waitForGitTest("create sheet to open") {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      let state = try XCTUnwrap(fixture.state)
      try await waitForGitTest("create sheet to finish loading") { !state.isLoading }

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createLoadFailedMessage)
      XCTAssertFalse(state.canSubmit)
      XCTAssertTrue(fixture.production.createSessions.isEmpty)
      let gitRequests = await fixture.gitRunner.requestCount()
      XCTAssertEqual(gitRequests, 0)
      fixture.production.modalCoordinator.cancelForTesting()
      try await waitForGitTest("presentation tasks to drain") {
        fixture.production.presentationTasks.isEmpty
      }
    }
  }

  private func withCreatePresentationFixture(
    pausesRemoteListing: Bool = false, hasBranches: Bool = true,
    hasRemoteBranch: Bool = true, address: String = "git@github.com:owner/repository.git",
    unpublishedPushAddress: String? = nil, fork: (former: String, current: String)? = nil,
    _ body: @MainActor (CreatePresentationFixture) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionModalTerminationRunner(
      headIsPublished: unpublishedPushAddress == nil, fork: fork)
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
      publishedUpstream: nil)
    let gitRunner = GitHubPresentationRefreshGitRunner(
      fullRef: prepared.query.localFullRef, objectID: prepared.query.localHeadObjectID,
      pausesRemoteListing: pausesRemoteListing,
      address: address, pushAddress: unpublishedPushAddress,
      forkAddress: fork.map { "git@github.com:\($0.former).git" })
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
    let fixture = CreatePresentationFixture(
      production: production, authority: authority, targetID: prepared.targetID,
      actionContext: actionContext, gitRunner: gitRunner)
    do {
      try await body(fixture)
    } catch {
      // A failed body skips its own cleanup; close the sheet so later tests don't inherit it.
      await fixture.abandon()
      throw error
    }
  }
}
