import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

/// The Files panel shows the folder of the focused pane and never another pane's.
@MainActor
final class FileTreeFocusedPaneFolderTests: XCTestCase {
  private var tabID: WorkspaceTabID = "tab-1"

  private func makeStore(
    records: [PaneContentRecord] = [], loader: RecordingFileTreeLoader = RecordingFileTreeLoader()
  ) -> FileTreeRuntimeStore {
    let store = FileTreeRuntimeStore(loader: { await loader.load($0) }, traceRecorder: nil)
    store.configurePanes { id in records.first { $0.id == id } }
    return store
  }

  private func terminal(_ id: PaneContentID, cwd: String) -> TerminalLikeActionContext {
    TerminalLikeActionContext(
      id: id, sourcePaneTitle: "zsh", sourcePaneIndex: 1, localCWD: cwd,
      resolvedTerminalContext: ResolvedTerminalContextSnapshot(
        workspaceID: "workspace-1", workspaceTabID: tabID, paneContentID: id,
        paneKind: .terminal, resolvedAt: Date(), localCWD: cwd))
  }

  private func sshTerminal(_ id: PaneContentID) -> TerminalLikeActionContext {
    TerminalLikeActionContext(
      id: id, sourcePaneTitle: "SSH", sourcePaneIndex: 2,
      resolvedTerminalContext: ResolvedTerminalContextSnapshot(
        workspaceID: "workspace-1", workspaceTabID: tabID, paneContentID: id,
        paneKind: .sshTerminal, resolvedAt: Date()))
  }

  private func context(
    selected: PaneActionContext?, last: TerminalLikeActionContext?
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Main"),
      selectedPane: selected, lastTerminalLikePane: last, activePanelMode: .files)
  }

  private func pane(_ record: PaneContentRecord) -> PaneActionContext {
    PaneActionContext(id: record.id, index: record.displayIndex, kind: record.kind, title: record.fallbackTitle)
  }

  private func ownerPreview(path: String, root: String?) throws -> PaneContentRecord {
    PaneContentRecord(
      id: "preview", displayIndex: 3, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: try LocalFileLocation(path: path, rootPath: root)),
      fallbackTitle: "Preview")
  }

  private func localDiff(root: String) -> PaneContentRecord {
    PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: root, repositoryID: GitRepositoryID(root: root, endpoint: .local),
        sourceWorkspaceID: "workspace-1", sourceWorkspaceTabID: tabID, sourcePaneContentID: "terminal"),
      fallbackTitle: "Diff")
  }

  private func diff(endpoint: GitRepositoryEndpoint) -> PaneContentRecord {
    PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: "/repo", repositoryID: GitRepositoryID(root: "/repo", endpoint: endpoint),
        sourceWorkspaceID: "workspace-1", sourceWorkspaceTabID: tabID, sourcePaneContentID: "terminal"),
      fallbackTitle: "Diff")
  }

  private func reconcile(_ store: FileTreeRuntimeStore, _ context: ActionContextSnapshot) async {
    await store.reconcileSelectedTab(context: context, liveTabIDs: [tabID])
  }

  func testOwnerPreviewShowsItsOwnRootEvenWhenAnSSHPaneWasLast() async throws {
    let preview = try ownerPreview(path: "/repo/docs/app.txt", root: "/repo")
    let store = makeStore(records: [preview])

    await reconcile(store, context(selected: pane(preview), last: sshTerminal("ssh")))

    let root = try XCTUnwrap(store.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(root.rootPath, "/repo")
    XCTAssertFalse(root.isRemote)
    XCTAssertEqual(root.sourcePaneContentID, "preview")
    XCTAssertEqual(root.sourcePaneTitle, "app.txt")
    XCTAssertEqual(root.sourcePaneIndex, 3)
  }

  func testOwnerPreviewShowsItsOwnRootNotTheLastLocalTerminalFolder() async throws {
    let preview = try ownerPreview(path: "/repo/docs/app.txt", root: "/repo")
    let store = makeStore(records: [preview])

    await reconcile(store, context(selected: pane(preview), last: terminal("terminal", cwd: "/elsewhere")))

    XCTAssertEqual(store.model(for: tabID)?.state.rootContext?.rootPath, "/repo")
  }

  func testOwnerPreviewWithoutARootShowsItsFolder() async throws {
    let preview = try ownerPreview(path: "/repo/docs/app.txt", root: nil)
    let store = makeStore(records: [preview])

    await reconcile(store, context(selected: pane(preview), last: terminal("terminal", cwd: "/elsewhere")))

    XCTAssertEqual(store.model(for: tabID)?.state.rootContext?.rootPath, "/repo/docs")
  }

  func testLocalDiffShowsItsRepositoryRoot() async throws {
    let diff = diff(endpoint: .local)
    let store = makeStore(records: [diff])

    await reconcile(store, context(selected: pane(diff), last: terminal("terminal", cwd: "/elsewhere")))

    let root = try XCTUnwrap(store.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(root.rootPath, "/repo")
    XCTAssertEqual(root.sourcePaneIndex, 4)
  }

  func testSSHDiffWithoutALiveSourceIsUnavailableInsteadOfBorrowingATerminal() async throws {
    let diff = diff(endpoint: .ssh(.testProfile()))
    let store = makeStore(records: [diff])
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in .list([]) }
      },
      launchIdentity: { _ in .testProfile() }, previewLocation: { _ in nil },
      sourceContext: { _ in nil })

    await reconcile(store, context(selected: pane(diff), last: terminal("terminal", cwd: "/elsewhere")))

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertNil(model.state.rootContext)
    XCTAssertEqual(model.state.directoryState, .unavailable(.remoteUnavailable))
  }

  func testSSHDiffShowsItsRepositoryRootThroughItsSourcePane() async throws {
    let diff = diff(endpoint: .ssh(.testProfile()))
    let store = makeStore(records: [diff])
    let resolved = ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1", workspaceTabID: tabID, paneContentID: "terminal",
      paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
      remoteCapabilitySessionID: "helper",
      remoteCWD: RemoteLocation(authority: "example.invalid", path: "/elsewhere", trust: .reported),
      cwdSource: .sshRemote)
    let source = TerminalLikeActionContext(
      id: "terminal", sourcePaneTitle: "SSH", sourcePaneIndex: 1, resolvedTerminalContext: resolved)
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in .list([]) }
      },
      launchIdentity: { $0 == "terminal" ? .testProfile() : nil }, previewLocation: { _ in nil },
      sourceContext: { $0 == "terminal" ? source : nil })

    await reconcile(store, context(selected: pane(diff), last: source))

    let root = try XCTUnwrap(store.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(root.rootPath, "/repo")
    XCTAssertTrue(root.isRemote)
    XCTAssertEqual(root.sourcePaneContentID, "terminal")
  }

  func testPaneWithoutAFolderIsEmptyInsteadOfBorrowingTheLastTerminal() async throws {
    let browser = PaneContentRecord(id: "browser", displayIndex: 5, kind: .browser, fallbackTitle: "Browser")
    let store = makeStore(records: [browser])

    await reconcile(store, context(selected: pane(browser), last: terminal("terminal", cwd: "/work")))

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertNil(model.state.rootContext)
    XCTAssertEqual(model.state.directoryState, .unavailable(.noFolder))
  }

  func testNoSelectedPaneIsEmptyNotMissingATerminal() async throws {
    let store = makeStore(records: [])

    await reconcile(store, context(selected: nil, last: terminal("terminal", cwd: "/work")))

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertEqual(model.state.directoryState, .unavailable(.noFolder))
  }

  func testTerminalKeepsItsWorkingDirectory() async throws {
    let store = makeStore()
    let terminal = terminal("terminal", cwd: "/work")
    let selected = PaneActionContext(
      id: "terminal", index: 1, kind: .terminal, title: "zsh",
      resolvedTerminalContext: terminal.resolvedTerminalContext)

    await reconcile(store, context(selected: selected, last: terminal))

    let root = try XCTUnwrap(store.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(root.rootPath, "/work")
    XCTAssertEqual(root.sourcePaneContentID, "terminal")
  }

  func testExpandedFoldersSurviveAPaneWithoutAFolder() async throws {
    let loader = RecordingFileTreeLoader(childKind: .directory)
    let browser = PaneContentRecord(id: "browser", displayIndex: 5, kind: .browser, fallbackTitle: "Browser")
    let store = makeStore(records: [browser], loader: loader)
    let terminal = terminal("terminal", cwd: "/work")
    let terminalPane = PaneActionContext(
      id: "terminal", index: 1, kind: .terminal, title: "zsh",
      resolvedTerminalContext: terminal.resolvedTerminalContext)
    let atTerminal = context(selected: terminalPane, last: terminal)

    await reconcile(store, atTerminal)
    let model = try XCTUnwrap(store.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState,
      let entry = listing.entries.first
    else { return XCTFail("Expected the root listing") }
    model.toggleExpansion(entry.id)

    await reconcile(store, context(selected: pane(browser), last: terminal))
    XCTAssertNil(model.state.rootContext)
    await reconcile(store, atTerminal)

    XCTAssertEqual(model.state.rootContext?.rootPath, "/work")
    XCTAssertTrue(model.state.expandedEntryIDs.contains(entry.id))
  }

  func testTheSameFolderAcrossTerminalDiffAndPreviewKeepsTheTreeAsIs() async throws {
    let loader = RecordingFileTreeLoader(childKind: .directory)
    let diffRecord = diff(endpoint: .local)
    let preview = try ownerPreview(path: "/repo/docs/app.txt", root: "/repo")
    let store = makeStore(records: [diffRecord, preview], loader: loader)
    let term = terminal("terminal", cwd: "/repo")
    let termPane = PaneActionContext(
      id: "terminal", index: 1, kind: .terminal, title: "zsh",
      resolvedTerminalContext: term.resolvedTerminalContext)
    await reconcile(store, context(selected: termPane, last: term))
    let model = try XCTUnwrap(store.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
    else { return XCTFail("Expected the root listing") }
    model.toggleExpansion(entry.id)
    let loads = await loader.directoryPaths().count
    let generation = model.state.requestGeneration
    let search = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: tabID)
    let searchRoot = try search.retarget(rootContext: XCTUnwrap(model.state.rootContext))
    let queryGeneration = search.queryGeneration

    for (selected, index) in [(pane(diffRecord), 4), (pane(preview), 3), (termPane, 1)] {
      await reconcile(store, context(selected: selected, last: term))
      // Search must keep its index when only the pane changes.
      XCTAssertEqual(try search.retarget(rootContext: XCTUnwrap(model.state.rootContext)), searchRoot)
      XCTAssertEqual(search.queryGeneration, queryGeneration, "\(selected.id)")
      XCTAssertEqual(model.state.rootContext?.rootPath, "/repo")
      XCTAssertEqual(model.state.rootContext?.sourcePaneIndex, index)
      XCTAssertTrue(model.state.expandedEntryIDs.contains(entry.id), "\(selected.id)")
      XCTAssertEqual(model.state.requestGeneration, generation, "\(selected.id)")
      let now = await loader.directoryPaths().count
      XCTAssertEqual(now, loads, "\(selected.id) must not reload the tree")
    }
  }

  func testSpellingAFolderThroughASymlinkKeepsTheSameTree() async throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("tree-canonical-\(UUID().uuidString)", isDirectory: true)
    let real = base.appendingPathComponent("real", isDirectory: true)
    let link = base.appendingPathComponent("link", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    defer { try? FileManager.default.removeItem(at: base) }
    let physical = try XCTUnwrap(realpath(real.path, nil).map { String(cString: $0) })

    let loader = RecordingFileTreeLoader(childKind: .directory)
    let diffRecord = localDiff(root: link.path)
    let store = makeStore(records: [diffRecord], loader: loader)
    let term = terminal("terminal", cwd: physical)
    let termPane = PaneActionContext(
      id: "terminal", index: 1, kind: .terminal, title: "zsh",
      resolvedTerminalContext: term.resolvedTerminalContext)
    await reconcile(store, context(selected: termPane, last: term))
    let model = try XCTUnwrap(store.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
    else { return XCTFail("Expected the root listing") }
    model.toggleExpansion(entry.id)
    let loads = await loader.directoryPaths().count

    await reconcile(store, context(selected: pane(diffRecord), last: term))

    XCTAssertEqual(model.state.rootContext?.rootPath, physical)
    XCTAssertTrue(model.state.expandedEntryIDs.contains(entry.id))
    let now = await loader.directoryPaths().count
    XCTAssertEqual(now, loads, "the other spelling must not reload the tree")
  }

  func testAFileOpenedFromACanonicalizedTreeStillPreviewsAndKeepsItsLinks() async throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("tree-preview-\(UUID().uuidString)", isDirectory: true)
    let real = base.appendingPathComponent("real", isDirectory: true)
    let link = base.appendingPathComponent("link", isDirectory: true)
    try FileManager.default.createDirectory(
      at: real.appendingPathComponent("sub", isDirectory: true), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    defer { try? FileManager.default.removeItem(at: base) }
    try "[next](sub/b.md)".write(to: real.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
    try "b".write(to: real.appendingPathComponent("sub/b.md"), atomically: true, encoding: .utf8)
    let physical = try XCTUnwrap(realpath(real.path, nil).map { String(cString: $0) })

    let diffRecord = localDiff(root: link.path)
    let store = FileTreeRuntimeStore(traceRecorder: nil)
    store.configurePanes { id in id == diffRecord.id ? diffRecord : nil }
    let atDiff = context(selected: pane(diffRecord), last: nil)
    await reconcile(store, atDiff)
    XCTAssertEqual(store.model(for: tabID)?.state.rootContext?.rootPath, physical)

    var opened: LocalFileLocation?
    let result = store.openPreview(
      FileTreeActionTarget(
        actionID: "file_tree.open_preview", path: physical + "/a.md", rootPath: physical),
      context: atDiff
    ) { location, _ in
      opened = location
      return .succeeded
    }
    XCTAssertEqual(result, .succeeded)
    let location = try XCTUnwrap(opened)
    XCTAssertEqual(location.path, physical + "/a.md")
    XCTAssertEqual(location.rootPath, physical)

    let loaded = await LocalFilePreviewService().load(
      FilePreviewRuntimeLoadRequest(
        requestID: "request-1",
        identity: FilePreviewRequestIdentity(
          workspaceID: "workspace-1", tabID: tabID, paneID: "preview", location: location,
          generation: .initial)))
    guard case .text = loaded.resolution else {
      return XCTFail("Expected a text preview, got \(loaded.resolution)")
    }
    let next = FilePreviewHostPath.resolve("sub/b.md", relativeTo: .local(location))
    XCTAssertEqual(next?.path, physical + "/sub/b.md")
  }

  func testTheRootKeepsItsAnchorPaneWhileActionsFollowTheFocusedPane() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("tree-anchor-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
    let diffRecord = localDiff(root: path)
    let store = makeStore(records: [diffRecord])
    let term = terminal("terminal", cwd: path)
    let termPane = PaneActionContext(
      id: "terminal", index: 1, kind: .terminal, title: "zsh",
      resolvedTerminalContext: term.resolvedTerminalContext)
    await reconcile(store, context(selected: termPane, last: term))

    let atDiff = context(selected: pane(diffRecord), last: term)
    await reconcile(store, atDiff)

    let root = try XCTUnwrap(store.model(for: tabID)?.state.rootContext)
    XCTAssertEqual(root.sourcePaneContentID, "terminal")
    XCTAssertEqual(root.actingPaneContentID, "diff")
    let refreshed = store.refresh(
      FileTreeActionTarget(actionID: "file_tree.refresh", rootPath: path), context: atDiff)
    XCTAssertEqual(refreshed, .succeeded)
  }

  @MainActor
  private final class ReadGate {
    private(set) var count = 0
    var holdNext = false
    var focusMoved = false
    private var continuation: CheckedContinuation<Void, Never>?
    var isHolding: Bool { continuation != nil }

    /// Mirrors the owner's read authorisation: a read begun for the SSH pane is refused once
    /// focus has left that pane.
    func read() async throws {
      count += 1
      let begunBeforeTheMove = !focusMoved
      if holdNext {
        holdNext = false
        await withCheckedContinuation { continuation = $0 }
      }
      if begunBeforeTheMove && focusMoved { throw SSHRemoteFilesError.staleContext }
    }

    func release() {
      continuation?.resume()
      continuation = nil
    }
  }

  private struct SSHFolderFixture {
    let store: FileTreeRuntimeStore
    let counter: ReadGate
    let terminal: TerminalLikeActionContext
    let records: [PaneContentRecord]
  }

  /// An SSH pane at `/work` with a remote preview and an SSH diff rooted at the same folder.
  private func sshFolderFixture(previewRoot: String = "/work") throws -> SSHFolderFixture {
    let counter = ReadGate()
    let preview = PaneContentRecord(
      id: "preview", displayIndex: 3, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(
        location: .remote(
          try RemoteFileLocation(
            sourcePaneContentID: "ssh", launchIdentity: .testProfile(), rootPath: previewRoot,
            path: previewRoot + "/a.txt"))),
      fallbackTitle: "Preview")
    let sshDiff = PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: "/work", repositoryID: GitRepositoryID(root: "/work", endpoint: .ssh(.testProfile())),
        sourceWorkspaceID: "workspace-1", sourceWorkspaceTabID: tabID, sourcePaneContentID: "ssh"),
      fallbackTitle: "Diff")
    let records = [preview, sshDiff]
    let store = makeStore(records: records)
    let terminal = sshTerminalAt("/work", session: "helper")
    store.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { _, _ in
          try await counter.read()
          return .list([.init(name: "src", kind: .directory, size: 0)])
        }
      },
      launchIdentity: { $0 == "ssh" ? .testProfile() : nil },
      previewLocation: { id in preview.id == id ? preview.filePreviewContext?.location.remote : nil },
      sourceContext: { $0 == "ssh" ? terminal : nil })
    return SSHFolderFixture(store: store, counter: counter, terminal: terminal, records: records)
  }

  private func sshTerminalAt(_ path: String, session: String) -> TerminalLikeActionContext {
    TerminalLikeActionContext(
      id: "ssh", sourcePaneTitle: "SSH", sourcePaneIndex: 2,
      resolvedTerminalContext: ResolvedTerminalContextSnapshot(
        workspaceID: "workspace-1", workspaceTabID: tabID, paneContentID: "ssh",
        paneKind: .sshTerminal, resolvedAt: Date(),
        remoteConnectionGeneration: SSHCapabilityConnectionGeneration(),
        remoteCapabilitySessionID: session,
        remoteCWD: RemoteLocation(authority: "example.invalid", path: path, trust: .reported),
        providerResourceGeneration: 0, cwdSource: .sshRemote))
  }

  private func sshPane(_ terminal: TerminalLikeActionContext) -> PaneActionContext {
    PaneActionContext(
      id: "ssh", index: 2, kind: .sshTerminal, title: "SSH",
      resolvedTerminalContext: terminal.resolvedTerminalContext)
  }

  func testTheSameSSHFolderAcrossTerminalPreviewAndDiffKeepsTheTreeAsIs() async throws {
    let fixture = try sshFolderFixture()
    let store = fixture.store
    let atSSH = context(selected: sshPane(fixture.terminal), last: fixture.terminal)
    await reconcile(store, atSSH)
    let model = try XCTUnwrap(store.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
    else { return XCTFail("Expected the root listing") }
    model.toggleExpansion(entry.id)
    model.select(entry.id)
    let token = model.state.rootContext?.remoteRootID
    let generation = model.state.requestGeneration
    let loads = await fixture.counter.count

    for selected in [pane(fixture.records[0]), pane(fixture.records[1]), sshPane(fixture.terminal)] {
      await reconcile(store, context(selected: selected, last: fixture.terminal))
      XCTAssertEqual(model.state.rootContext?.rootPath, "/work", "\(selected.id)")
      XCTAssertTrue(model.state.expandedEntryIDs.contains(entry.id), "\(selected.id)")
      XCTAssertEqual(model.state.selectedEntryID, entry.id, "\(selected.id)")
      XCTAssertEqual(model.state.rootContext?.remoteRootID, token, "\(selected.id)")
      XCTAssertEqual(model.state.requestGeneration, generation, "\(selected.id)")
      let now = await fixture.counter.count
      XCTAssertEqual(now, loads, "\(selected.id) must not reload the tree")
      let refresh = FileTreeActionTarget(
        actionID: "file_tree.refresh", rootPath: "/work", remoteRootID: token)
      XCTAssertEqual(
        store.refresh(refresh, context: context(selected: selected, last: fixture.terminal)),
        .succeeded, "\(selected.id) acts on the tree")
    }

    // Keeping the tree does not let another session act on it.
    let redeployed = sshTerminalAt("/work", session: "helper-2")
    let refresh = FileTreeActionTarget(
      actionID: "file_tree.refresh", rootPath: "/work", remoteRootID: token)
    guard case .unavailable = store.refresh(refresh, context: context(selected: sshPane(redeployed), last: redeployed))
    else { return XCTFail("Another SSH session must not act on the tree") }
  }

  func testAReadInFlightWhenFocusMovesWithinTheFolderStillLands() async throws {
    for inFolder in [false, true] {
      let fixture = try sshFolderFixture()
      let store = fixture.store
      let gate = fixture.counter
      let atSSH = context(selected: sshPane(fixture.terminal), last: fixture.terminal)
      let atPreview = context(selected: pane(fixture.records[0]), last: fixture.terminal)
      let pending: Task<Void, Never>
      if inFolder {
        await reconcile(store, atSSH)
        let model = try XCTUnwrap(store.model(for: tabID))
        guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
        else { return XCTFail("Expected the root listing") }
        model.toggleExpansion(entry.id)
        gate.holdNext = true
        pending = Task { await model.loadOpenedDirectory(path: "/work/src") }
      } else {
        gate.holdNext = true
        pending = Task { await reconcile(store, atSSH) }
      }
      while !gate.isHolding { await Task.yield() }
      gate.focusMoved = true
      await reconcile(store, atPreview)
      gate.release()
      await pending.value

      let state = try XCTUnwrap(store.model(for: tabID)).state
      if case .loaded = state.directoryState {} else {
        XCTFail("The root must end up listed, got \(state.directoryState) (inFolder: \(inFolder))")
      }
      XCTAssertTrue(state.refreshFailures.isEmpty, "no failure badge (inFolder: \(inFolder))")
      if inFolder, case .loaded? = state.directoryStates["/work/src"] {} else if inFolder {
        XCTFail("The folder must end up listed, got \(String(describing: state.directoryStates["/work/src"]))")
      }
    }
  }

  /// The drain applies each pass's retarget only after the pass before it has finished, so a read
  /// can come back refused before the retarget for the new focus runs.
  func testTheDrainReadsAgainAFolderWhoseReadStraddledAFocusMove() async throws {
    for hadListing in [false, true] {
      let workspaceStore = WorkspaceStore(defaultTerminalCWD: "/work", now: Date())
      tabID = workspaceStore.selectedTabStore.selectedTabID
      let fixture = try sshFolderFixture()
      let store = fixture.store
      let gate = fixture.counter
      let coordinator = FilesRuntimeCoordinator(
        workspaceStore: workspaceStore,
        filePreviewRuntimeStore: FilePreviewRuntimeStore(
          loader: { await LocalFilePreviewService().load($0) }, traceRecorder: nil),
        fileTreeRuntimeStore: store,
        fileSearchRuntimeStore: FileSearchRuntimeStore(
          indexStore: FileSearchIndexStore(database: try StorageTestFixture.migratedDatabase()),
          traceRecorder: nil),
        fileWatchRefreshCoordinator: FileWatchRefreshCoordinator(
          startWatching: { _ in fatalError("Remote trees are not watched") },
          treeRefresh: { _, _ in false }, previewRefresh: { _ in false }))
      var current = context(selected: sshPane(fixture.terminal), last: fixture.terminal)
      func drain() async {
        await coordinator.reconcileFileTreeRuntimes(currentActionContext: { current }, paneOwner: { _ in nil })
      }
      await drain()
      let model = try XCTUnwrap(store.model(for: tabID))
      guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
      else { return XCTFail("Expected the root listing") }
      model.toggleExpansion(entry.id)
      if hadListing { await model.loadOpenedDirectory(path: "/work/src") }

      // A read for the folder is in flight when focus moves; the drain has not run yet.
      gate.holdNext = true
      let read = Task { await model.loadOpenedDirectory(path: "/work/src") }
      while !gate.isHolding { await Task.yield() }
      gate.focusMoved = true
      current = context(selected: pane(fixture.records[0]), last: fixture.terminal)
      gate.release()
      await read.value
      let straddled = model.state
      XCTAssertTrue(
        straddled.refreshFailures["/work/src"] != nil || straddled.directoryStates["/work/src"] == .unavailable(.remoteUnavailable),
        "the refused read is shown as a failure until the drain runs (hadListing: \(hadListing))")

      await drain()

      if case .loaded? = model.state.directoryStates["/work/src"] {} else {
        XCTFail("The folder must be read again, got \(String(describing: model.state.directoryStates["/work/src"])) (hadListing: \(hadListing))")
      }
      XCTAssertTrue(model.state.refreshFailures.isEmpty, "no failure badge (hadListing: \(hadListing))")
    }
  }

  func testAnotherSSHFolderOrANewSessionStillRetargets() async throws {
    let other = try sshFolderFixture(previewRoot: "/other")
    let atSSH = context(selected: sshPane(other.terminal), last: other.terminal)
    await reconcile(other.store, atSSH)
    let model = try XCTUnwrap(other.store.model(for: tabID))
    guard case .loaded(let listing, _) = model.state.directoryState, let entry = listing.entries.first
    else { return XCTFail("Expected the root listing") }
    model.toggleExpansion(entry.id)
    let token = model.state.rootContext?.remoteRootID

    await reconcile(other.store, context(selected: pane(other.records[0]), last: other.terminal))
    XCTAssertEqual(model.state.rootContext?.rootPath, "/other")
    XCTAssertNotEqual(model.state.rootContext?.remoteRootID, token)
    XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)

    await reconcile(other.store, atSSH)
    model.toggleExpansion(entry.id)
    let back = model.state.rootContext?.remoteRootID
    let redeployed = sshTerminalAt("/work", session: "helper-2")
    await reconcile(other.store, context(selected: sshPane(redeployed), last: redeployed))
    XCTAssertNotEqual(model.state.rootContext?.remoteRootID, back)
    XCTAssertTrue(model.state.expandedEntryIDs.isEmpty)
  }

  func testActionsFollowTheFocusedPaneFolder() async throws {
    let preview = try ownerPreview(path: "/repo/docs/app.txt", root: "/repo")
    let browser = PaneContentRecord(id: "browser", displayIndex: 5, kind: .browser, fallbackTitle: "Browser")
    let store = makeStore(records: [preview, browser])
    let last = sshTerminal("ssh")

    for id: ActionID in ["file_tree.refresh", "file_tree.reveal_in_finder", "file_tree.open_externally"] {
      let request = ActionRequest(id: id)
      XCTAssertEqual(
        store.actionAvailability(request, context: context(selected: pane(preview), last: last)),
        .available, "\(id) should follow the owner preview")
      guard
        case .unavailable(let unavailable) = store.actionAvailability(
          request, context: context(selected: pane(browser), last: last))
      else { return XCTFail("\(id) should be unavailable for a pane without a folder") }
      XCTAssertEqual(unavailable.diagnosticCode, "missing_file_tree_root")
    }
  }
}
