import Foundation
import IbudoCommands
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoCore
@testable import IbudoTerminalRuntime

extension ForwardedFilesOwnershipTests {
  func testVisibleSSHPreviewLoadsWithoutFocusAndDropsReadAfterRemoval() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, otherSplit: true, previewRoot: root)
    await ssh.allowCapturedFileReads(root: root)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let paneID: PaneContentID = "ssh-preview"
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID, "other-terminal")
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: paneID)?.content else { return false }
      return content.text == "owner preview"
    }

    await ssh.holdPreviewRead(root: root)
    addTeardownBlock { await ssh.resumeFileSearch() }
    let model = try XCTUnwrap(graph.files.previews.model(for: paneID))
    let read = Task { await graph.files.previews.refresh(paneID: paneID) }
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reading = await ssh.isFileSearchPaused
    XCTAssertTrue(reading)
    // The server's batch removes the preview; the viewer reconciles its previews from the store.
    guard case .closed = graph.workspaceStore.selectedTabStore.closePaneContent(paneID, in: tabID)
    else { return XCTFail("Could not remove the preview") }
    graph.files.reconcile()
    try await waitForFiles { model.isClosed }
    await ssh.resumeFileSearch()
    let published = await read.value
    XCTAssertFalse(published)
    XCTAssertNil(graph.files.previews.model(for: paneID))
  }

  func testVisibleSSHPreviewIsWatchedThroughTheOwnerWhateverHasFocus() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, otherSplit: true, previewRoot: root)
    await ssh.allowCapturedFileReads(root: root)
    let (_, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
        .union(ForwardedFilesRuntime.sshTreeWatchMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let paneID: PaneContentID = "ssh-preview"
    try await waitForFiles {
      guard case .text = graph.files.previews.model(for: paneID)?.content else { return false }
      return true
    }
    _ = graph.claimFocus("other-terminal", in: tabID)
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    XCTAssertTrue(tab.isPaneVisible(paneID) && tab.focusState.selectedPaneContentID != paneID)
    graph.files.reconcile()
    for _ in 0..<200 where await ssh.watchedRoots.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    let watched = await ssh.watchedRoots
    XCTAssertEqual(Set(watched), [root], "The helper follows the preview's folder.")
    let noise = await ssh.watchedNoise
    XCTAssertEqual(Set(noise), [FileTreePolicy.defaultNoiseNames], "The viewer's list is sent.")

    let readsBefore = await ssh.fileRequests.filter { $0.hasPrefix("fs.read") }.count
    await ssh.publishWatchChange(paths: ["sub/notes.txt", "notes.txt.swp"])
    try await Task.sleep(for: .milliseconds(100))
    let readsAfterSubfolder = await ssh.fileRequests.filter { $0.hasPrefix("fs.read") }.count
    XCTAssertEqual(readsAfterSubfolder, readsBefore, "A change of another file is not the file.")

    await ssh.publishWatchChange(paths: ["notes.txt"])
    for _ in 0..<200 {
      if await ssh.fileRequests.filter({ $0.hasPrefix("fs.read") }).count > readsBefore { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let readsAfterFolder = await ssh.fileRequests.filter { $0.hasPrefix("fs.read") }.count
    XCTAssertGreaterThan(readsAfterFolder, readsBefore, "A change of the file reloads the preview.")
  }

  func testForwardedFilesKeepTheTreeWhenFocusMovesBetweenAnSSHPaneAndItsPreview() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, previewRoot: root)
    await ssh.reportFileSearchCWD(root)
    await ssh.allowCapturedFileReads(root: root)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == root
    }
    _ = graph.claimFocus("nested-pane", in: tabID)
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    func rows() -> [String] {
      FileTreePanelModel(presentation: graph.files.tree.presentation()).visibleRows.map(\.entry.name)
    }
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.isRemote == true && rows() == ["notes.txt"] }
    let entry = try XCTUnwrap(
      FileTreePanelModel(presentation: graph.files.tree.presentation()).visibleRows.first?.entry.id)
    graph.files.tree.select(entry)
    let before = graph.files.tree.presentation().state

    for paneID: PaneContentID in ["ssh-preview", "nested-pane", "ssh-preview"] {
      _ = graph.claimFocus(paneID, in: tabID)
      let target = try XCTUnwrap(ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()))
      XCTAssertEqual(target.rootPath, root, "\(paneID)")
      graph.files.tree.reconcile()
      try await Task.sleep(for: .milliseconds(100))
      let state = graph.files.tree.presentation().state
      XCTAssertEqual(state.rootContext?.remoteRootID, before.rootContext?.remoteRootID, "\(paneID)")
      XCTAssertEqual(state.requestGeneration, before.requestGeneration, "\(paneID)")
      XCTAssertEqual(state.selectedEntryID, entry, "\(paneID)")
      XCTAssertEqual(rows(), ["notes.txt"], "\(paneID)")
      // The tree reads through the focused pane's own target, so a refresh still works.
      guard case .succeeded = graph.dispatch(.init(id: "file_tree.refresh")) else {
        return XCTFail("Could not refresh the tree from \(paneID)")
      }
      try await Task.sleep(for: .milliseconds(100))
      XCTAssertEqual(rows(), ["notes.txt"], "\(paneID) after refresh")
      XCTAssertTrue(graph.files.tree.presentation().state.refreshFailures.isEmpty, "\(paneID)")
    }

    // The tree keeps reading through the focused pane's own target.
    _ = graph.claimFocus("ssh-preview", in: tabID)
    graph.files.tree.reconcile()
    let previewTarget = try XCTUnwrap(
      ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext())?.remoteContext)
    let list = try SSHRemoteFilesRequest(method: .list, root: root, path: root)
    let listed = try await graph.files.readSSHTree(target: previewTarget, request: list)
    guard case .list(let entries, _) = listed else { return XCTFail("Expected a listing") }
    XCTAssertEqual(entries.map(\.name), ["notes.txt"])

    // Keeping the tree does not widen what a read may name: another session or pane is refused.
    func target(pane: PaneContentID? = nil, session: String? = nil) -> TerminalContextTarget {
      TerminalContextTarget(
        locality: .remote, paneContentID: pane ?? previewTarget.paneContentID,
        cwdSource: previewTarget.cwdSource, path: previewTarget.path,
        remoteConnectionGeneration: previewTarget.remoteConnectionGeneration,
        remoteCapabilitySessionID: session ?? previewTarget.remoteCapabilitySessionID,
        remoteSession: previewTarget.remoteSession, remoteTool: previewTarget.remoteTool,
        registrationGeneration: previewTarget.registrationGeneration)
    }
    for other in [target(session: "other-session"), target(pane: "other-pane")] {
      do {
        _ = try await graph.files.readSSHTree(target: other, request: list)
        XCTFail("A target other than the focused pane's session must not be readable")
      } catch {
        XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext)
      }
    }
  }

  func testForwardedListingInFlightWhenFocusMovesToThePreviewStillLands() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, previewRoot: root)
    await ssh.reportFileSearchCWD(root)
    await ssh.allowCapturedFileReads(root: root)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == root
    }
    _ = graph.claimFocus("nested-pane", in: tabID)
    await ssh.holdTreeList(root: root)
    addTeardownBlock { await ssh.resumeFileSearch() }
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reading = await ssh.isFileSearchPaused
    XCTAssertTrue(reading)

    // The listing began under the SSH pane; focus moves to its preview before it returns.
    _ = graph.claimFocus("ssh-preview", in: tabID)
    graph.files.tree.reconcile()
    // `reconcile` queued the retarget on the main actor ahead of this yield, and the held
    // listing cannot return meanwhile, so the model has the preview's target when it is released.
    await Task.yield()
    await ssh.resumeFileSearch()

    try await waitForFiles {
      FileTreePanelModel(presentation: graph.files.tree.presentation()).visibleRows.map(\.entry.name)
        == ["notes.txt"]
    }
    let state = graph.files.tree.presentation().state
    guard case .loaded = state.directoryState else {
      return XCTFail("The root must end up listed, got \(state.directoryState)")
    }
    XCTAssertTrue(state.refreshFailures.isEmpty)
  }

  func testRestoredOwnerSSHPreviewRetriesAfterReadFinishesInHiddenTab() async throws {
    let (owner, ssh, _) = try nestedToolOwner(
      reportsCWD: true, previewRoot: "/repo", initialOtherTab: true)
    await ssh.allowCapturedFileReads(root: "/repo")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(client: client, identity: owner.identity).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    defer { runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations() }
    let store = runtime.workspaceTabStore
    XCTAssertEqual(store.selectedTabID, "initial-tab")
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: store)
    try await waitForFiles {
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
    }
    await runtime.reconcileFilePreviewRuntimes()
    let model = try XCTUnwrap(runtime.filePreviewRuntimeStore.model(for: "ssh-preview"))
    XCTAssertEqual(model.state, .idle)

    func selectTab(_ id: String) {
      let request = ActionRequest(
        id: "workspace_tab.select", payload: ["workspace_tab_id": .string(id)])
      XCTAssertEqual(
        runtime.terminalToolRuntimeCoordinator.dispatchObservedAction(
          request, context: runtime.currentActionContextSnapshot()),
        .succeeded(ActionDispatchReceipt(actionID: request.id)))
    }

    await ssh.holdPreviewRead(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    selectTab("files-tab")
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reading = await ssh.isFileSearchPaused
    XCTAssertTrue(reading)
    selectTab("initial-tab")
    await ssh.resumeFileSearch()
    await runtime.reconcileFilePreviewRuntimes()
    XCTAssertEqual(model.state, .idle)

    selectTab("files-tab")
    try await waitForFiles { model.hasLoadedContent }
    guard case .text(let contents) = model.content else {
      return XCTFail("Restored SSH preview did not load when its tab became visible")
    }
    XCTAssertEqual(contents.text, "owner preview")
  }

  func testForwardedTreeRereadsARootRefusedWhileThePaneContextSettled() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, previewRoot: root)
    await ssh.reportFileSearchCWD(root)
    await ssh.allowCapturedFileReads(root: root)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == root
    }
    _ = graph.claimFocus("nested-pane", in: tabID)
    // The first read is refused as a new pane's context settles; later reads go through.
    var reads = 0
    graph.files.tree.store.configureRemote(
      loader: { [weak graph] target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { target, rpc in
          reads += 1
          if reads == 1 { throw SSHRemoteFilesError.staleContext }
          guard let graph else { throw SSHRemoteFilesError.unavailable }
          return try await graph.files.readSSHTree(target: target, request: rpc)
        }
      },
      launchIdentity: { [weak graph] paneID in
        graph?.workspaceStore.selectedTabStore.selectedTab?.paneContents
          .first { $0.id == paneID }?.sshTerminalContext?.launchIdentity
      })
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles { reads == 1 }
    try await waitForFiles {
      graph.files.tree.presentation().state.directoryState == .unavailable(.remoteUnavailable)
    }

    graph.files.reconcile()
    try await waitForFiles {
      FileTreePanelModel(presentation: graph.files.tree.presentation()).visibleRows.map(\.entry.name)
        == ["notes.txt"]
    }
    XCTAssertEqual(reads, 2)
  }

  func testAViewersSSHPreviewOutlivesADropAndRereadsOnReconnect() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, previewRoot: "/repo")
    await ssh.allowCapturedFileReads(root: "/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.union(Self.fileMethods))
    graph.standInSSHServer(ssh)
    withExtendedLifetime(viewer) {}

    try await assertPreviewOutlivesADrop(
      ssh, registry: graph.terminalRuntimeRegistry,
      preview: { graph.files.previews.model(for: "ssh-preview") })
  }

  func testTheOwnersSSHPreviewOutlivesADropAndRereadsOnReconnect() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, previewRoot: "/repo")
    await ssh.allowCapturedFileReads(root: "/repo")
    let runtime = try await ownerRuntime(owner)
    runtime.standInSSHServer(ssh)
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: runtime.workspaceTabStore)
    try await waitForFiles {
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state
        == .ready
    }
    await runtime.reconcileFilePreviewRuntimes()

    try await assertPreviewOutlivesADrop(
      ssh, registry: runtime.terminalRuntimeRegistry,
      preview: { runtime.filePreviewRuntimeStore.model(for: "ssh-preview") })
  }

  private func assertPreviewOutlivesADrop(
    _ ssh: OwnerPaneService, registry: TerminalRuntimeRegistry,
    preview: @escaping @MainActor () -> FilePreviewRuntimeModel?
  ) async throws {
    let read = "fs.read:/repo/notes.txt"
    func shownText() -> String? {
      // What the pane draws, which stays through a reload.
      guard let model = preview(), model.presentedResolution != nil,
        case .text(let text) = model.content
      else { return nil }
      return text.text
    }
    try await waitForFiles { shownText() == "owner preview" }
    let generation = registry.managedSSHResource(for: "nested-pane")?.generation

    await ssh.simulateClosedConnection()
    try await waitForFiles {
      registry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state != .ready
    }
    for _ in 0..<20 {
      try await Task.sleep(for: .milliseconds(5))
      XCTAssertEqual(shownText(), "owner preview")
    }
    let before = await ssh.fileRequests.filter { $0 == read }.count

    _ = try await ssh.reconnectFromServer(paneID: "nested-pane", expectedGeneration: generation)
    var reread = before
    for _ in 0..<200 where reread == before {
      XCTAssertEqual(shownText(), "owner preview")
      try await Task.sleep(for: .milliseconds(10))
      reread = await ssh.fileRequests.filter { $0 == read }.count
    }
    XCTAssertGreaterThan(reread, before, "the reconnect did not read the file again")
    XCTAssertEqual(shownText(), "owner preview")
  }

  func testForwardedFilesRetriesTheOwnersHelperWithoutReconnecting() async throws {
    let (owner, ssh, resource) = try nestedToolOwner(reportsCWD: true)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
        .union(["ssh.retry_remote_helper"]))
    let paneID: PaneContentID = "nested-pane"
    try await waitForFiles { graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ready }
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.isRemote == true }
    await ssh.publishSSH(state: "connected", helper: "unavailable", milestones: [])
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .unavailable
    }
    try await waitForFiles {
      FileTreePanelModel(presentation: graph.files.tree.presentation()).remoteRecoveryRequest != nil
    }
    let model = FileTreePanelModel(presentation: graph.files.tree.presentation())
    let request = try XCTUnwrap(model.remoteRecoveryRequest)
    guard case .succeeded = graph.dispatch(request) else { return XCTFail("Could not retry the helper") }
    try await waitForFiles { graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ready }
    XCTAssertEqual(graph.terminalRuntimeRegistry.managedSSHResource(for: paneID), resource)
    let methods = await ssh.methods
    XCTAssertEqual(methods.filter { $0 == "ssh.retry_remote_helper" }, ["ssh.retry_remote_helper"])
    XCTAssertFalse(methods.contains("ssh.reconnect"))
  }

  func testForwardedImagePasteShowsLoadingUntilEveryOperationFinishes() async throws {
    let (_, graph) = try await makeRuntime()
    let paneID: PaneContentID = "files-terminal"
    let surface = try XCTUnwrap(graph.selectedSurface())
    let tab = try XCTUnwrap(surface.tabID(for: paneID))
    let paste = graph.terminalRuntimeRegistry.imagePasteCoordinator
    let origin = SSHImagePasteOrigin(
      paneContentID: paneID, processGeneration: .init(), workspaceTabID: nil, windowID: nil)
    var release: [Int: CheckedContinuation<[String], any Error>] = [:]
    var delivered: [String] = []
    func enqueue(_ id: Int) {
      paste.enqueue(.init(
        origin: origin, byteCount: 1, fileCount: 1, clipboardMetadata: nil,
        upload: { _, _ in try await withCheckedThrowingContinuation { release[id] = $0 } },
        cleanup: { _ in true }, isCurrent: { true },
        deliver: { delivered.append($0); return true }))
    }
    defer {
      for continuation in release.values { continuation.resume(throwing: CancellationError()) }
    }
    enqueue(1)
    enqueue(2)
    XCTAssertEqual(surface.controller.tab(tab)?.isLoading, true)
    try await waitForFiles { release[1] != nil }
    release.removeValue(forKey: 1)?.resume(returning: ["/owner/image.png"])
    try await waitForFiles { release[2] != nil }
    XCTAssertEqual(delivered, ["/owner/image.png"])
    XCTAssertEqual(surface.controller.tab(tab)?.isLoading, true)
    release.removeValue(forKey: 2)?.resume(throwing: SSHImagePasteError.deliveryFailed)
    try await waitForFiles { surface.controller.tab(tab)?.isLoading == false }
    enqueue(3)
    try await waitForFiles { release[3] != nil }
    XCTAssertEqual(surface.controller.tab(tab)?.isLoading, true)
    paste.cancel(paneID)
    release.removeValue(forKey: 3)?.resume(returning: ["/owner/cancelled.png"])
    try await waitForFiles { surface.controller.tab(tab)?.isLoading == false }
    XCTAssertEqual(delivered, ["/owner/image.png"])
  }

  func testForwardedFilesUploadUsesManagedOwnerPaneAndFolder() async throws {
    let (owner, _, _) = try nestedToolOwner(reportsCWD: true)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles { graph.liveSSHContext(paneID: "nested-pane", tabID: tabID) != nil }
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/srv/app" }
    let panel = FileTreePanelModel(presentation: graph.files.tree.presentation())
    let request = try XCTUnwrap(panel.uploadRequest)
    var usedOwner: CopyPickerOwner?
    graph.prepareUploadPicker = { [weak graph] request, context in
      guard let origin = graph?.uploadPickerOrigin(request, context: context) else { return nil }
      XCTAssertEqual(origin.explicitPane, "nested-pane")
      XCTAssertEqual(origin.profileID, OwnerPaneService.profileID)
      XCTAssertEqual(origin.folder, "/srv/app")
      return { usedOwner = origin.owner }
    }
    defer { graph.prepareUploadPicker = { _, _ in nil } }
    guard case .succeeded = graph.dispatch(request) else { return XCTFail("Could not dispatch Upload") }
    XCTAssertEqual(usedOwner, .server(owner.identity.serverID))
  }

  func testOwnerSSHPreviewRestoresAndAcceptsViewerComment() async throws {
    let (owner, ssh, _) = try nestedToolOwner(
      reportsCWD: true, otherSplit: true, snippetTitle: "SSH fixture")
    let client = ServerServiceClient(transport: owner)
    let session = ServerSessionService(client: client, identity: owner.identity)
    let loaded = try await session.read().value
    await owner.session.setReplies((1...4).map { .mutation("owner-write-\($0)") })
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/srv/app").plan(
      from: loaded.snapshot.storageRows)
    let writer = ServerSessionPersistence(
      service: session, revision: "remote", owner: .local)
    let ownerRuntime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client), restorePlan: plan,
      serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let ownerComposer = ComposerCommentObserver(
      service: ServerComposerService(client: client, identity: owner.identity),
      workspaceStore: ownerRuntime.workspaceStore, didChange: {})
    let tabID = ownerRuntime.workspaceTabStore.selectedTabID
    ownerComposer.observe([tabID])
    addTeardownBlock { @MainActor in
      ownerComposer.observe([])
      ownerRuntime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await ownerRuntime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    ownerRuntime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: ownerRuntime.workspaceTabStore)
    try await waitForFiles {
      ownerRuntime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
    }
    let root = "/nvim/project"
    let path = root + "/notes.txt"
    await ssh.allowCapturedFileReads(root: root)
    let ownerContext = try XCTUnwrap(ownerRuntime.actionContext(tabID: tabID))
    let source = try XCTUnwrap(
      ownerRuntime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == "nested-pane" })
    let previewLocation = try RemoteFileLocation(
      sourcePaneContentID: "nested-pane",
      launchIdentity: try XCTUnwrap(source.sshTerminalContext?.launchIdentity), rootPath: root,
      path: path)
    _ = ownerRuntime.paneCreateServer
    let result = ToolOpenRuntime.$sourcePaneID.withValue("nested-pane") {
      ownerRuntime.openToolSSHPreview?(previewLocation, nil, ownerContext)
    }
    XCTAssertEqual(result, .succeeded)
    try await waitForPaneArrival {
      ownerRuntime.workspaceTabStore.selectedTab?.paneContents.contains {
        $0.filePreviewContext?.location.path == path
      } == true
    }
    let projected = try SessionSnapshotProjection().snapshot(
      from: ownerRuntime.workspaceStore, selectedWindowID: SessionRestoreFixture.windowID, now: Date())
    XCTAssertTrue(projected.paneTabs.contains { $0.kind == "filePreview" })
    // The real server keeps the connection keys it wrote on the SSH pane row.
    let saved = ServerSessionSnapshot(
      rows: try SessionRestoreFixture.settingConnection(
        projected, paneID: "nested-pane",
        resource: OwnerPaneService.persistedResource(owner: owner.identity), state: .init(state: .connected)))
    let ownerPreview = try XCTUnwrap(
      ownerRuntime.workspaceTabStore.selectedTab?.paneContents.first { $0.filePreviewContext?.location.path == path })
    _ = ownerRuntime.focusPaneKeyboardOwner(
      "other-terminal", tabID: tabID, context: ownerContext, reason: .paneFocusAction)
    XCTAssertEqual(ownerRuntime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "other-terminal")
    await ownerRuntime.reconcileFilePreviewRuntimes()
    _ = await ownerRuntime.filePreviewRuntimeStore.refresh(paneID: ownerPreview.id)
    guard case .text(let content) = ownerRuntime.filePreviewRuntimeStore.model(for: ownerPreview.id)?.content else {
      return XCTFail("The owner could not read its preview")
    }
    XCTAssertEqual(content.text, "owner preview")
    try await writer.finishSaving()
    await owner.session.setReplies([.layout("preview", saved), .mutation("viewer-write")])
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(ServerComposerService.methods)
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tab = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab)
    let preview = try XCTUnwrap(tab.paneContents.first { $0.filePreviewContext?.location.path == path })
    XCTAssertEqual(tab.layoutState.slotRecords.first { $0.id == "nested-slot" }?.contentIDs, ["nested-pane", preview.id])
    _ = graph.claimFocus(preview.id, in: tabID)
    try await assertForwardedSSHPreview(graph, paneID: preview.id, root: root)

    let model = try XCTUnwrap(graph.files.previews.model(for: preview.id))
    let location = try XCTUnwrap(model.context.location.remote)
    let target = try XCTUnwrap(graph.files.previews.remoteRuntime?.commentTarget(for: location))
    let lineRange = try ComposerSourceLineRange(startLine: 1, endLine: 1)
    let added = await graph.files.commentBridge.actions.add(.init(
      workspaceTabID: tabID, paneContentID: preview.id, location: .remote(location),
      remoteTarget: target, previewContentID: model.contentID,
      lineRange: lineRange, selectedText: "owner preview", commentText: "Hello"))
    XCTAssertEqual(added, .updated)
    let stored = try await graph.composerService.list(tabID: tabID).value.comments
    let comment = try XCTUnwrap(stored.first).sourceComment()
    XCTAssertEqual(comment.commentText, "Hello")
    try await waitForFiles {
      ownerRuntime.workspaceTabStore.selectedTabComposerState?.composerDraft.sourceComments == [comment]
        && graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [comment]
    }
    let edited = await graph.files.commentBridge.actions.update(.init(
      workspaceTabID: tabID, paneContentID: preview.id, location: .remote(location),
      remoteTarget: target, previewContentID: model.contentID,
      commentID: comment.id, commentText: "Edited"))
    XCTAssertEqual(edited, .updated)
    let editedComment = try comment.updatingCommentText("Edited")
    try await waitForFiles {
      ownerRuntime.workspaceTabStore.selectedTabComposerState?.composerDraft.sourceComments == [editedComment]
        && graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [editedComment]
    }

    await ssh.removePreviewFile(path)
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
    }
    _ = await graph.files.previews.refresh(paneID: preview.id)
    guard case .failed(.missing, _) = model.state else { return XCTFail("Expected a missing preview") }
    // A failed preview owns no tree: the viewer must not borrow the SSH pane's live cwd.
    XCTAssertNil(ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()))
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    try await waitForFiles {
      graph.files.tree.presentation().state.directoryState == .unavailable(.remoteUnavailable)
    }
    XCTAssertNil(graph.files.tree.presentation().state.rootContext)
    // Focusing the SSH pane itself still roots at its live cwd.
    _ = graph.claimFocus("nested-pane", in: tabID)
    let fallback = try XCTUnwrap(ForwardedFilesTree.rootTarget(graph: graph, context: graph.actionContext()))
    XCTAssertEqual(fallback.rootPath, "/srv/next")
    let listing = try await graph.files.readSSHTree(
      target: try XCTUnwrap(fallback.remoteContext),
      request: SSHRemoteFilesRequest(method: .list, root: fallback.rootPath, path: fallback.rootPath))
    guard case .list(let entries, _) = listing else { return XCTFail("Expected a fallback SSH listing") }
    XCTAssertEqual(entries.map(\.name), ["notes.txt"])
  }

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
      return capability.state == .ready && capability.generation == oldGeneration
        && graph.composerProjection(for: tab)?.composerDraft.sourceComments == [comment]
    }
    let terminal = graph.actionContext().lastTerminalLikePane?.resolvedTerminalContext
    XCTAssertEqual(
      terminal?.remoteConnectionGeneration,
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)?.generation)
    XCTAssertEqual(graph.composerProjection(for: tab)?.unavailableSourceCommentIDs, [])
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tab), .updated)
    let preview = try await openedPreview(
      in: graph.workspaceStore.selectedTabStore, location: location)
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

  func testRemoteMarkdownSiblingLinkOpensOnTheSameOwnerHostAndRejectsOtherPaths() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, extraMutations: 2)
    let (_, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.fileMethods.union(ServerComposerService.methods)
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    let tab = graph.workspaceStore.selectedTabStore.selectedTabID
    let pane = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    let launch = try XCTUnwrap(pane.sshTerminalContext?.launchIdentity)
    let root = "/srv/app"
    let location = try RemoteFileLocation(
      sourcePaneContentID: pane.id, launchIdentity: launch, rootPath: root, path: root + "/a.md")
    let target = ResolvedTerminalContextSnapshot(
      workspaceID: graph.workspaceStore.selectedWorkspaceID, workspaceTabID: tab,
      paneContentID: pane.id, paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: OwnerPaneService.helperID,
      remoteCWD: RemoteLocation(authority: launch.address, path: root, trust: .reported),
      cwdSource: .sshRemote
    ).contextTarget
    let comment = try ComposerSourceComment(
      id: .init("owner-ssh-sibling"), location: .remote(location),
      lineRange: .init(startLine: 1, endLine: 1), selectedText: "owner preview",
      commentText: "Note", remoteTarget: target)
    try await SharedComposerComments(
      service: ServerComposerService(client: .init(transport: owner), identity: owner.identity)
    ).add(comment, tabID: tab)
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id)?.location.path == root
        && graph.composerProjection(for: tab)?.composerDraft.sourceComments == [comment]
    }
    await ssh.allowCapturedFileReads(root: root)
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tab), .updated)
    let markdown = try await openedPreview(
      in: graph.workspaceStore.selectedTabStore, location: location)
    try await waitForFiles {
      graph.files.previews.model(for: markdown.id)?.hasLoadedContent == true
    }

    func openSibling(_ path: String) -> ActionDispatchResult {
      graph.dispatch(
        ActionRequest(
          id: "file_preview.open_remote_sibling",
          payload: ["pane_id": .string(markdown.id.rawValue), "path": .string(path)]))
    }
    let sibling = try RemoteFileLocation(
      sourcePaneContentID: pane.id, launchIdentity: launch, rootPath: root,
      path: root + "/docs/b.md")
    guard case .succeeded = openSibling(sibling.path) else {
      return XCTFail("Sibling link did not open")
    }
    try await waitForFiles {
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains {
        $0.filePreviewContext?.location == .remote(sibling)
      } == true
    }
    var reads: [String] = []
    for _ in 0..<100 where !reads.contains("fs.read:" + sibling.path) {
      try await Task.sleep(for: .milliseconds(50))
      reads = await ssh.fileRequests
    }
    XCTAssertTrue(reads.contains("fs.read:" + sibling.path), "\(reads)")

    let before = graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.count
    for path in ["/etc/passwd", root + "/../etc/passwd", "docs/relative.md"] {
      if case .succeeded = openSibling(path) { XCTFail("Opened \(path)") }
    }
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.count, before)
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
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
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
        .init(id: "git.open_diff_pane", payload: ["path": .string("a.txt")]),
        context: graph.actionContext()),
      .succeeded(.init(actionID: "git.open_diff_pane")))
    let changes = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = git.renderDiff(
      .init(
        workspaceTabID: tab, paneContentID: changes.id, displayIndex: 0, title: "Changes",
        kind: .diff, paneContent: changes, isKeyboardFocused: true))
    try await waitForFiles {
      git.diff.diffDocument(for: changes.id)?.files.first?.hunks != nil
    }
    let document = try XCTUnwrap(git.diff.diffDocument(for: changes.id))
    XCTAssertTrue(
      String(decoding: try JSONEncoder().encode(document), as: UTF8.self).contains(
        "only-on-remote-owner"))

    await ssh.allowCapturedFileReads(root: "/repo")
    let repo = try XCTUnwrap(git.store.model(for: tab)?.state.resolvedContext)
    let changesIdentity = try XCTUnwrap(git.diff.diffNativeActionIdentity(for: changes.id))
    let native = try XCTUnwrap(git.diff.nativeDiffSupport(identity: changesIdentity))
    XCTAssertNil(native.provider.performFileAction(native.context, "a.txt", .openPreview))
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.path, "/repo/a.txt")
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else { return false }
      return content.text == "owner preview"
    }
    XCTAssertNil(git.store.sidebarDiffProvider.performFileAction(repo, "a.txt", .openPreview))
    let hostFiles = await owner.fileRequests
    XCTAssertFalse(hostFiles.contains("files.read"))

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

  func testForwardedSSHComposerDiffRecoversCapturedRepositoryAfterCWDChanges() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner, methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(ServerComposerService.methods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")) else {
      return XCTFail("Could not open Git")
    }
    let initialGit = try XCTUnwrap(graph.git)
    try await waitForFiles {
      initialGit.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.first?.path == "a.txt"
    }
    let repo = try XCTUnwrap(initialGit.store.model(for: tabID)?.state.resolvedContext)
    let sidebar = initialGit.store.sidebarDiffProvider
    let path = try XCTUnwrap(RepositoryRelativePath(rawValue: "a.txt"))
    let file = try await sidebar.file(repo, path, .unstaged)
    let line = try XCTUnwrap(file.hunks?.flatMap(\.lines).first { $0.kind == .addition })
    let anchor = DiffSelectionAnchor(
      start: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: 0),
      end: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    let session = try XCTUnwrap(sidebar.commentSession(repo, file, 3))
    let added = await session.mutate(.add(anchor, "Captured SSH diff"))
    XCTAssertEqual(added, .updated)
    let stored = await owner.composerAdds
    let comment = try XCTUnwrap(stored.first).sourceComment()

    await ssh.reportFileSearchCWD("/srv/next")
    viewer.remoteServers.activateLocal()
    let selected = viewer.remoteServers.dispatchSwitcherAction(.select(.init(
      serverID: graph.serverID, resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selected else { return XCTFail("Could not show owner's workspace") }
    let git = try XCTUnwrap(graph.git)
    XCTAssertTrue(initialGit === git)
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
        && graph.composerProjection(for: tabID)?.composerDraft.sourceComments == [comment]
    }
    XCTAssertNil(git.store.executionRuntime?.commentBundle(for: comment))
    XCTAssertTrue(graph.composerCommentSourceIsAvailable(comment, tabID: tabID))
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tabID), .updated)
    let changes = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = git.renderDiff(.init(
      workspaceTabID: tabID, paneContentID: changes.id, displayIndex: 0, title: "Changes",
      kind: .diff, paneContent: changes, isKeyboardFocused: true))
    try await waitForFiles { git.diff.diffDocument(for: changes.id)?.files.first?.hunks != nil }
    let bundle = try XCTUnwrap(git.store.executionRuntime?.capturedBundle(for: changes.id))
    XCTAssertEqual(bundle.repositoryID, repo.repositoryID)
    XCTAssertTrue(comment.matchesLiveRemoteTarget(bundle.receipt?.terminalTarget))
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
        from: snapshot.snapshot.storageRows),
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
    let git = runtime.gitFocusedRepoRuntimeStore
    let repo = try XCTUnwrap(git.model(for: tab)?.state.resolvedContext)
    let path = try XCTUnwrap(RepositoryRelativePath(rawValue: "local-ssh.txt"))
    let sidebar = git.sidebarDiffProvider
    let file = try await sidebar.file(repo, path, .unstaged)
    let line = try XCTUnwrap(file.hunks?.flatMap(\.lines).first { $0.kind == .addition })
    let anchor = DiffSelectionAnchor(
      start: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: 0),
      end: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    let session = try XCTUnwrap(sidebar.commentSession(repo, file, 3))
    let added = await session.mutate(.add(anchor, "Captured local SSH diff"))
    XCTAssertEqual(added, .updated)
    runtime.serveDiffOpens()
    let store = runtime.workspaceTabStore
    let comment = try XCTUnwrap(store.selectedTab?.composerState.composerDraft.sourceComments.first)
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      runtime.refreshedTerminalLikeContext(paneID: repo.sourcePaneContentID, tabID: tab)?.remoteCWD == "/srv/next"
    }
    let execution = try XCTUnwrap(git.executionRuntime)
    execution.retain(tabs: [], panes: [repo.sourcePaneContentID])
    XCTAssertNil(execution.commentBundle(for: comment))
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(comment, tabID: tab))
    XCTAssertEqual(openWorkspaceTabComposerSourceComment(
      tabID: tab, commentID: comment.id, runtime: runtime, projection: nil), .updated)
    let changes = try await awaitDiffPane(in: store)
    _ = runtime.diffRuntimeCoordinator.paneContentRenderer { _ in true }(.init(
      workspaceTabID: tab, paneContentID: changes.id, displayIndex: 0, title: "Changes",
      kind: .diff, paneContent: changes, isKeyboardFocused: true))
    try await waitForFiles {
      runtime.diffRuntimeCoordinator.diffDocument(for: changes.id)?.files.first?.hunks != nil
    }
    let bundle = try XCTUnwrap(execution.capturedBundle(for: changes.id))
    XCTAssertEqual(bundle.repositoryID, repo.repositoryID)
    XCTAssertTrue(comment.matchesLiveRemoteTarget(bundle.receipt?.terminalTarget))
  }
}
