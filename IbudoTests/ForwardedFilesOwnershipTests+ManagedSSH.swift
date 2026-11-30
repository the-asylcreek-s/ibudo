import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

extension ForwardedFilesOwnershipTests {
  func testManagedSSHCommentOpensThroughOwnerUntilSessionCloses() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true)
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.fileMethods.union(ServerComposerService.methods)
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tab = graph.workspaceStore.selectedTabStore.selectedTabID
    let pane = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    let launch = try XCTUnwrap(pane.sshTerminalContext?.launchIdentity)
    let root = "/srv/app"
    let location = try RemoteFileLocation(
      sourcePaneContentID: pane.id, launchIdentity: launch, rootPath: root, path: root + "/a.txt")
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: graph.workspaceStore.selectedWorkspaceID, workspaceTabID: tab,
      paneContentID: pane.id, paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: OwnerPaneService.helperID,
      remoteCWD: RemoteLocation(authority: launch.address, path: root, trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    let comment = try ComposerSourceComment(
      id: .init("owner-ssh-comment"), location: .remote(location),
      lineRange: .init(startLine: 1, endLine: 1), selectedText: "owner preview",
      commentText: "Note",
      remoteTarget: target)
    try await SharedComposerComments(
      service: ServerComposerService(client: .init(transport: owner), identity: owner.identity)
    ).add(comment, tabID: tab)
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id)?.location.path == root
        && graph.composerProjection(for: tab)?.composerDraft.sourceComments == [comment]
    }

    XCTAssertTrue(graph.composerCommentSourceIsAvailable(comment, tabID: tab))
    await ssh.allowCapturedFileReads(root: root)
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id)?.location.path == "/srv/next"
    }
    let oldGeneration = graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)?
      .generation
    viewer.remoteServers.activateLocal()
    let selection = viewer.remoteServers.dispatchSwitcherAction(
      .select(
        .init(
          serverID: graph.serverID, resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selection else { return XCTFail("Could not reattach the viewer") }
    try await waitForFiles {
      guard let capability = graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)
      else {
        return false
      }
      return capability.state == .ready && capability.generation != oldGeneration
        && graph.composerProjection(for: tab)?.composerDraft.sourceComments == [comment]
    }
    let terminal = graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext
    XCTAssertEqual(
      terminal?.remoteConnectionGeneration,
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)?.generation)
    XCTAssertEqual(graph.composerProjection(for: tab)?.unavailableSourceCommentIDs, [])
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tab), .updated)
    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first {
        $0.filePreviewContext?.location == .remote(location)
      })
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else {
        return false
      }
      return content.text == "owner preview"
    }
    let reads = await ssh.fileRequests
    XCTAssertTrue(reads.contains("fs.read:" + location.path))

    await ssh.simulateClosedConnection()
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)?.state != .ready
    }
    XCTAssertEqual(graph.composerProjection(for: tab)?.unavailableSourceCommentIDs, [comment.id])
    XCTAssertEqual(
      graph.openComposerSourceComment(comment.id, tabID: tab),
      .unavailable(ComposerCommentActionHandlers.missingSource))
  }

  func testForwardedManagedSSHGitRetargetsAndRunsThroughOwner() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity),
      sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tab = graph.workspaceStore.selectedTabStore.selectedTabID
    let pane = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    let launch = try XCTUnwrap(pane.sshTerminalContext?.launchIdentity)
    let git = try XCTUnwrap(graph.git)
    XCTAssertEqual(
      graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")),
      .succeeded(.init(actionID: "workspace_tab.toggle_git_sidebar")))

    try await waitForFiles {
      guard case .unavailable(let unavailable) = git.store.model(for: tab)?.state else {
        return false
      }
      return unavailable.reason == .noRemoteCWD
    }
    await ssh.reportFileSearchCWD("/repo")
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id)?.location.path == "/repo"
    }
    let terminal = graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext
    XCTAssertEqual(terminal?.remoteCapabilitySessionID, connection.sessionID)
    XCTAssertEqual(terminal?.remoteCWD?.path, "/repo")

    try await waitForFiles {
      git.store.model(for: tab)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.map(
        \.path) == ["a.txt"]
    }
    let resolved = try XCTUnwrap(git.store.model(for: tab)?.state.resolvedContext)
    XCTAssertEqual(resolved.repositoryID.endpoint, .ssh(launch))
    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        .init(id: "git.open_changes", payload: ["path": .string("a.txt")]),
        context: graph.actionContext()),
      .succeeded(.init(actionID: "git.open_changes")))
    let changes = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first {
        $0.kind == .changes
      })
    _ = git.renderChanges(
      .init(
        workspaceTabID: tab, paneContentID: changes.id, displayIndex: 0, title: "Changes",
        kind: .changes, paneContent: changes, isKeyboardFocused: true))
    try await waitForFiles {
      git.diff.changesDocument(for: changes.id)?.files.first?.hunks != nil
    }
    let document = try XCTUnwrap(git.diff.changesDocument(for: changes.id))
    XCTAssertTrue(
      String(decoding: try JSONEncoder().encode(document), as: UTF8.self).contains(
        "only-on-remote-owner"))

    XCTAssertEqual(
      viewer.actionDispatcher.dispatch(
        .init(id: "git.stage_file", payload: ["path": .string("a.txt")]),
        context: graph.actionContext()),
      .succeeded(.init(actionID: "git.stage_file")))
    try await sshGit.waitForStageAndLeaseRelease()
    let staged = await sshGit.stagedPaths
    XCTAssertEqual(staged, ["a.txt"])
    try await waitForFiles {
      git.store.model(for: tab)?.state.resolvedContext?.snapshot?.workingTree.changedFiles
        .first?.stagedState == .modified
    }
  }

  func testLocalManagedSSHGitUsesOwnerHelper() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity),
      sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "local-ssh.txt", ssh: connection)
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
        from: snapshot.snapshot.storageRows, restoreOnStartup: .lastSession),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in
      runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    let tab = runtime.workspaceTabStore.selectedTabID
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: runtime.workspaceTabStore)
    try await waitForFiles {
      runtime.currentActionContextSnapshot().lastTerminalLikePane?.remoteCWD == "/repo"
    }
    _ = runtime.actionDispatcher.dispatch(
      .init(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContextSnapshot()
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitForFiles {
      runtime.workspaceGitStore?.model(for: tab)?.state.resolvedContext?.snapshot?
        .workingTree.changedFiles.map(\.path) == ["local-ssh.txt"]
    }
    let endpoint = runtime.workspaceGitStore?.model(for: tab)?.state.resolvedContext?.repositoryID
      .endpoint
    let launch = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext?.launchIdentity)
    XCTAssertEqual(endpoint, .ssh(launch))
  }
}
