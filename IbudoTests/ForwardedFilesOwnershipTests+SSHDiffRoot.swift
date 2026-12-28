import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// An SSH diff pane shows its repository root in the Files panel through its source pane's
/// managed session, and only while that diff pane is selected.
extension ForwardedFilesOwnershipTests {
  func testForwardedFilesShowTheSelectedSSHDiffRootAndNothingWhenItIsNotSelected() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let git = try XCTUnwrap(graph.git)
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForFiles {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.first?.path == "a.txt"
    }
    assertSSHDiffAction(viewer.actionDispatcher.dispatch(
      .init(id: "git.open_diff_pane", payload: ["path": .string("a.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    await ssh.allowCapturedFileReads(root: "/repo")
    // The terminal moves away from the repository, so only the diff pane names `/repo`.
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
    }
    _ = graph.claimFocus(diff.id, in: tabID)
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")))

    try await waitForFiles {
      let root = graph.files.tree.presentation().state.rootContext
      return root?.isRemote == true && root?.rootPath == "/repo"
        && FileTreePanelModel(presentation: graph.files.tree.presentation()).visibleRows.map(\.entry.name)
          == ["notes.txt"]
    }
    let diffTarget = try XCTUnwrap(
      ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext())?.remoteContext)
    let list = try SSHRemoteFilesRequest(method: .list, root: "/repo", path: "/repo")

    _ = graph.claimFocus("nested-pane", in: tabID)
    do {
      _ = try await graph.files.readSSHTree(target: diffTarget, request: list)
      XCTFail("An unselected SSH diff must not be readable")
    } catch {
      XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext)
    }
  }

  func testForwardedGitShowsTheSSHDiffRepositoryAfterTheSourceTerminalMoved() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let git = try XCTUnwrap(graph.git)
    func resolved() -> GitFocusedRepoContext? { git.store.model(for: tabID)?.state.resolvedContext }
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForFiles { resolved()?.snapshot?.workingTree.changedFiles.first?.path == "a.txt" }
    assertSSHDiffAction(viewer.actionDispatcher.dispatch(
      .init(id: "git.open_diff_pane", payload: ["path": .string("a.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
    }
    _ = graph.claimFocus(diff.id, in: tabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.id, diff.id)

    _ = await git.store.reconcileSelectedTab(context: graph.actionContext(), liveTabIDs: [tabID])
    XCTAssertEqual(resolved()?.repoRoot, "/repo", "\(String(describing: git.store.model(for: tabID)))")
    XCTAssertEqual(resolved()?.sourcePaneContentID, "nested-pane")
  }

  /// The panes of a hidden Mac lose their SSH viewers, so the read on return comes too early.
  func testAnSSHCommitDiffIsReadAgainOnceItsPaneIsBackAfterAWorkspaceSwitch() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    graph.standInSSHServer(ssh)
    await ssh.publishSSH(state: "connected", milestones: [])
    let tabs = graph.workspaceStore.selectedTabStore
    let tabID = tabs.selectedTabID
    let git = try XCTUnwrap(graph.git)
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForFiles {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot != nil
    }
    assertSSHDiffAction(viewer.actionDispatcher.dispatch(
      .init(id: "git.open_diff_pane"), context: graph.actionContext()))
    var pane = try await awaitDiffPane(in: tabs)
    let objectID = String(repeating: "b", count: 40)
    pane.diffContext = try XCTUnwrap(pane.diffContext)
      .replacingCapturedSource(.commit(objectID: try GitObjectID(objectID)))
    tabs.replacePaneContent(pane.id, with: pane, in: tabID)
    _ = git.renderDiff(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: pane.displayIndex,
      title: pane.effectiveTitle, kind: .diff, paneContent: pane, isKeyboardFocused: true))
    let reads = { await sshGit.gitCommands.filter { $0.joined().contains(objectID) }.count }
    try await eventually { await reads() > 0 }
    try await waitForFiles { git.diff.diffPanePresentationState(for: pane.id) != .loading }

    viewer.remoteServers.activateLocal()
    try await Task.sleep(for: .milliseconds(30))
    let hidden = await reads()
    switchBack(viewer, to: graph)

    try await eventually { await reads() > hidden }
  }

  func testForwardedGitFollowsAnSSHPreviewThroughTheOwnersSession() async throws {
    let resolved = try await forwardedGitContextForSSHPreview(resourceOwner: nil)
    XCTAssertEqual(resolved?.repoRoot, "/repo")
  }

  /// The preview's source pane names a session from the owner's previous epoch: the viewer must not
  /// run Git through whatever session its registry holds for that pane.
  func testForwardedGitRefusesAnSSHPreviewWhoseSourceSessionIsNotTheOwners() async throws {
    let stale = ServerIdentity(serverID: "remote-owner", epoch: "previous-epoch")
    let resolved = try await forwardedGitContextForSSHPreview(resourceOwner: stale)
    XCTAssertNil(resolved)
  }

  private func forwardedGitContextForSSHPreview(
    resourceOwner: ServerIdentity?
  ) async throws -> GitFocusedRepoContext? {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(
      reportsCWD: true, git: sshGit, previewRoot: "/repo", resourceOwner: resourceOwner)
    // The terminal is elsewhere, so only the preview names `/repo`.
    await ssh.reportFileSearchCWD("/srv/next")
    await ssh.allowCapturedFileReads(root: "/repo")
    let (_, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let git = try XCTUnwrap(graph.git)
    // The viewer's registry holds a ready session for the source pane in both cases.
    try await waitForFiles {
      graph.terminalRuntimeRegistry.managedSSHResource(for: "nested-pane") != nil
        && graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
    }
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    _ = graph.claimFocus("ssh-preview", in: tabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.id, "ssh-preview")
    _ = await git.store.reconcileSelectedTab(context: graph.actionContext(), liveTabIDs: [tabID])
    return git.store.model(for: tabID)?.state.resolvedContext
  }

  func testOwnerFilesShowTheSelectedSSHDiffRootAndRefuseItOnceAnotherPaneIsSelected() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("/repo")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(client: client, identity: identity).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in
      runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    let tabID = runtime.workspaceTabStore.selectedTabID
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: runtime.workspaceTabStore)
    try await waitForFiles {
      runtime.currentActionContextSnapshot().lastTerminalLikePane?.remoteCWD == "/repo"
    }
    func dispatch(_ id: ActionID, _ payload: [String: ActionPayload] = [:]) {
      assertSSHDiffAction(runtime.actionDispatcher.dispatch(
        .init(id: id, payload: payload), context: runtime.currentActionContextSnapshot()))
    }
    dispatch("workspace_tab.toggle_git_sidebar")
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitForFiles {
      runtime.workspaceGitStore?.model(for: tabID)?.state.resolvedContext?.snapshot?
        .workingTree.changedFiles.map(\.path) == ["a.txt"]
    }
    runtime.serveDiffOpens()
    dispatch("git.open_diff_pane", ["path": .string("a.txt")])
    let diff = try await awaitDiffPane(in: runtime)
    await ssh.allowCapturedFileReads(root: "/repo")
    // The terminal moves away from the repository, so only the diff pane names `/repo`.
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      runtime.refreshedTerminalLikeContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD == "/srv/next"
    }
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, diff.id)
    dispatch("workspace_tab.toggle_files_sidebar")
    await runtime.reconcileFileTreeRuntimes()

    let model = try XCTUnwrap(runtime.fileTreeRuntimeStore.model(for: tabID))
    try await waitForFiles {
      model.state.rootContext?.isRemote == true && model.state.rootContext?.rootPath == "/repo"
        && FileTreePanelModel(state: model.state).visibleRows.map(\.entry.name) == ["notes.txt"]
    }

    // Another pane is selected before the panel retargets: the diff root is no longer readable.
    dispatch("pane.focus", [
      "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string("nested-pane"),
    ])
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, "nested-pane")
    let reads = await ssh.fileRequests.count
    _ = await model.loadRoot()
    // The refused read never reaches the helper; the listing already on screen is kept.
    let readsAfter = await ssh.fileRequests.count
    XCTAssertEqual(readsAfter, reads)
  }

  func assertSSHDiffAction(
    _ result: ActionDispatchResult, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .succeeded = result else { return XCTFail("Action failed: \(result)", file: file, line: line) }
  }
}
