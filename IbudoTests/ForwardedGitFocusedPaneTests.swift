import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class ForwardedGitFocusedPaneTests: ForwardedGitWorkspaceTestCase {
  func testForwardedGitPanelFollowsTheFocusedPane() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    func step(_ name: String, _ predicate: () -> Bool) async throws {
      do { try await waitUntil(predicate) } catch {
        let selected = graph.actionContext().selectedPane?.id
        XCTFail("\(name): selected=\(String(describing: selected)) state=\(String(describing: git.store.model(for: tabID)?.state))")
        throw error
      }
    }
    try await step("terminal") { git.store.model(for: tabID)?.state.resolvedContext?.repoRoot == "/repo" }
    let terminalContext = try XCTUnwrap(git.store.model(for: tabID)?.state.resolvedContext)
    let terminalID = terminalContext.sourcePaneContentID

    assertSuccess(fixture.runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = graph.claimFocus(diff.id, in: tabID)
    try await step("diff \(diff.id)") {
      git.store.model(for: tabID)?.state.resolvedContext?.sourcePaneContentID == diff.id
    }
    XCTAssertEqual(graph.actionContext().repo?.sourcePaneContentID, diff.id)
    // The same folder is the same Git target: no new request, nothing reset.
    XCTAssertEqual(git.store.model(for: tabID)?.state.resolvedContext?.requestID, terminalContext.requestID)

    var unfocused = graph.actionContext()
    unfocused.selectedPane = nil
    guard case .unavailable(let reason) = git.store.focusedSource(unfocused) else {
      return XCTFail("A pane without a folder must not borrow the last terminal")
    }
    XCTAssertEqual(reason, .noFolder)

    _ = graph.claimFocus(terminalID, in: tabID)
    try await step("back to terminal \(terminalID)") {
      git.store.model(for: tabID)?.state.resolvedContext?.sourcePaneContentID == terminalID
    }
    XCTAssertEqual(git.store.model(for: tabID)?.state.resolvedContext?.requestID, terminalContext.requestID)
    XCTAssertEqual(graph.actionContext().repo?.sourcePaneContentID, terminalID)
  }

  func testImagePreviewsOutliveAWorkspaceSwitch() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let graph = try fixture.activateRemote()
    let git = try XCTUnwrap(graph.git)
    let previews = git.store.imagePreviews

    fixture.servers.activateLocal()
    XCTAssertTrue(graph.git === git)
    _ = try fixture.activateRemote()
    XCTAssertTrue(graph.git === git)
    XCTAssertTrue(git.store.imagePreviews === previews)
  }

  func testThePanelComesBackAsItWasAfterAWorkspaceSwitch() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    func model() -> GitFocusedRepoRuntimeModel? { graph.git?.store.model(for: tabID) }
    try await waitUntil { model()?.state.resolvedContext?.repoRoot == "/repo" }
    let scope = CapturedDiffSource.branch(GitBranchScopeRefs(base: nil, against: "refs/heads/main"))
    let before = try XCTUnwrap(model())
    before.setExpandedPanelNodeIDs(["owner.txt"])
    before.selectPanelPath("owner.txt")
    before.setPanelScrollAnchor("owner.txt")
    before.updateCommitDraft("half a message")
    graph.git?.store.selectSidebarDiffScope(scope, context: graph.actionContext())
    before.selectPanelTab(.history)
    try await fixture.remote.waitForWatch()

    fixture.servers.activateLocal()
    try await fixture.remote.waitForWatchCancellation()
    try await Task.sleep(for: .milliseconds(50))
    let requests = await fixture.remote.gitRequests
    await fixture.remote.changeFile(to: "changed-while-hidden.txt")
    // What a layout batch or a reported folder asks for while the Mac is hidden.
    graph.git?.scheduleReconcile()
    graph.git?.reconcileDiffPanes()
    try await Task.sleep(for: .milliseconds(100))
    let hiddenRequests = await fixture.remote.gitRequests
    XCTAssertEqual(hiddenRequests, requests)

    _ = try fixture.activateRemote()
    let after = try XCTUnwrap(model())
    XCTAssertTrue(after === before)
    XCTAssertEqual(after.state.resolvedContext?.repoRoot, "/repo", "The kept panel shows at once.")
    XCTAssertEqual(after.expandedPanelNodeIDs, ["owner.txt"])
    XCTAssertEqual(after.selectedPanelPath, "owner.txt")
    XCTAssertEqual(after.panelScrollAnchor, "owner.txt")
    XCTAssertEqual(after.commitDraft, "half a message")
    XCTAssertEqual(after.selectedPanelTab, .history)
    XCTAssertEqual(graph.git?.store.sidebarDiffScope(for: tabID), scope)
    try await waitUntil {
      after.state.resolvedContext?.snapshot?.workingTree.changedFiles.map(\.path)
        == ["changed-while-hidden.txt"]
    }
  }

  func testAResolveInterruptedByASwitchResolvesOnReturn() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    await fixture.remote.pauseNextDiscovery()
    let graph = try fixture.activateRemote()
    addTeardownBlock { await fixture.remote.resumeDiscovery() }
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await fixture.remote.waitForPausedDiscovery()

    fixture.servers.activateLocal()
    _ = try fixture.activateRemote()
    // The interrupted read is still waiting; the return must not wait for it.
    try await waitUntil {
      graph.git?.store.model(for: tabID)?.state.resolvedContext?.repoRoot == "/repo"
    }
    await fixture.remote.resumeDiscovery()
  }

  func testAConfirmationOpenedBeforeASwitchIsRefusedAfterReturning() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    await fixture.remote.setPaletteBranch("owner-topic")
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    func model() -> GitFocusedRepoRuntimeModel? { graph.git?.store.model(for: tabID) }
    try await waitUntil { model()?.state.resolvedContext?.repoRoot == "/repo" }
    await model()?.refreshSnapshot(kind: .manual, operationID: nil, slices: [.branch])
    try await waitUntil {
      model()?.state.resolvedContext?.snapshot?.branches
        .contains { $0.fullRefName == "refs/heads/owner-topic" } == true
    }
    let request = ActionRequest(
      id: "git.delete_branch",
      payload: [
        "repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/owner-topic"),
        "object_id": .string(String(repeating: "a", count: 40)),
      ])
    let initial = try await graph.dispatchAsync(request)
    guard case .requiresConfirmation(let prompt) = initial else {
      return XCTFail("Expected a confirmation, got \(initial)")
    }

    fixture.servers.activateLocal()
    _ = try fixture.activateRemote()
    try await waitUntil { graph.actionContext().repo?.root == "/repo" }
    let result = try await graph.dispatchAsync(request, confirmation: .confirmed(prompt.id))
    guard case .succeeded = result else { return }
    XCTFail("A confirmation from before the switch must not act after it")
  }

  func testForwardedSidebarTogglesReachTheObservableProjection() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let graph = try fixture.activateRemote()

    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    XCTAssertEqual(
      graph.projection.selectedSidebarPresentation, .init(activeMode: .git, isVisible: true))

    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    XCTAssertEqual(graph.projection.selectedSidebarPresentation?.isVisible, false)
  }

  func testForwardedGitKeepsItsTargetBetweenPanesOfOneRepository() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    func model() -> GitFocusedRepoRuntimeModel? { git.store.model(for: tabID) }
    try await waitUntil { model()?.state.resolvedContext?.repoRoot == "/repo" }
    let terminalID = try XCTUnwrap(model()?.state.resolvedContext?.sourcePaneContentID)
    // The terminal works in a subfolder of the repository.
    func report(cwd: String) throws {
      graph.terminalMetadata.applyServerMetadata(.init(terminal: [
        terminalID.rawValue: try JSONDecoder().decode(
          ServerSessionService.TerminalMetadata.self,
          from: JSONSerialization.data(withJSONObject: ["cwd": cwd]))
      ]))
    }
    try report(cwd: "/repo/owner-subdir")
    try await waitUntil { model()?.state.resolvedContext?.localCWD == "/repo/owner-subdir" }
    let terminal = try XCTUnwrap(model()?.state.resolvedContext)

    assertSuccess(fixture.runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = graph.claimFocus(diff.id, in: tabID)
    try await waitUntil { model()?.state.resolvedContext?.sourcePaneContentID == diff.id }
    // The diff names the repository root, yet nothing resets.
    XCTAssertNotEqual(model()?.target?.localCWD, "/repo/owner-subdir")
    let onDiff = try XCTUnwrap(model()?.state.resolvedContext)
    XCTAssertEqual(onDiff.requestID, terminal.requestID)
    XCTAssertEqual(onDiff.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(
      GitSidebarDiffRevision(onDiff).presentation, GitSidebarDiffRevision(terminal).presentation)
    XCTAssertEqual(graph.actionContext().repo?.sourcePaneContentID, diff.id)

    _ = graph.claimFocus(terminalID, in: tabID)
    try await waitUntil { model()?.state.resolvedContext?.sourcePaneContentID == terminalID }
    XCTAssertEqual(model()?.state.resolvedContext?.requestID, terminal.requestID)

    // A folder outside the repository is a real retarget.
    try report(cwd: "/elsewhere")
    try await waitUntil { (model()?.contextGeneration ?? 0) > terminal.contextGeneration }
    // The old repository stays on screen until the new folder has resolved.
    try await waitUntil { model()?.state.resolvedContext == nil }
  }

  func testForwardedPullRequestActionOutlivesAChangeInTheCheckout() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods))
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let context = graph.actionContext()
    let store = try XCTUnwrap(graph.git?.store)
    let projection = try XCTUnwrap(store.currentActionGitHubProjection(context: context))
    let target = try XCTUnwrap(projection.pullRequestTargetIDs.values.first)
    let close = ActionRequest(id: "github.close_pull_request", payload: ["target_id": .string(target)])
    let workflow = try XCTUnwrap(graph.git?.github?.coordinator(for: close.id))
    guard case .requiresConfirmation(let prompt) = await workflow.closePullRequest(
      targetID: target, confirmation: .none)
    else { return XCTFail("Expected a close confirmation") }

    let repo = try XCTUnwrap(store.currentActionModel(context: context)?.state.resolvedContext)
    let changed = RuntimeLaunchBootstrapGitHubTests.gitContext(
      localRepositoryID: repo.repositoryID, tabID: repo.workspaceTabID,
      generation: repo.contextGeneration)
    XCTAssertNotEqual(workflow.captureLocalContext(changed), projection.repositoryTargetID)

    assertSuccess(
      try await graph.dispatchAsync(close, context: context, confirmation: .confirmed(prompt.id)))
    let closes = await fixture.remote.githubCloseOperations
    XCTAssertEqual(closes.count, 1)
  }

  func testForwardedGitDiffCommentFromADiffSourcePaneStillReopens() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    func resolved() -> GitFocusedRepoContext? { git.store.model(for: tabID)?.state.resolvedContext }
    try await waitUntil { resolved()?.repoRoot == "/repo" }
    assertSuccess(fixture.runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = graph.claimFocus(diff.id, in: tabID)
    try await waitUntil { resolved()?.sourcePaneContentID == diff.id }

    let comment = try gitDiffComment(context: try XCTUnwrap(resolved()))
    XCTAssertEqual(comment.diffProvenance?.diffContext?.sourcePaneContentID, diff.id)
    _ = graph.workspaceStore.selectedTabStore.addComposerSourceComment(comment, for: tabID)
    XCTAssertTrue(graph.composerCommentSourceIsAvailable(comment, tabID: tabID))
  }
}
