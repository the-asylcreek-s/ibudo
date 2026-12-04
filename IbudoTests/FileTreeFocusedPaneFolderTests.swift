import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// The Files panel shows the folder of the focused pane and never another pane's.
@MainActor
final class FileTreeFocusedPaneFolderTests: XCTestCase {
  private let tabID: WorkspaceTabID = "tab-1"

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
    XCTAssertFalse(root.sourcePaneHasNvimContext)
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

  func testSSHDiffExplainsItselfInsteadOfBorrowingATerminal() async throws {
    let diff = diff(endpoint: .ssh(.testProfile()))
    let store = makeStore(records: [diff])

    await reconcile(store, context(selected: pane(diff), last: terminal("terminal", cwd: "/elsewhere")))

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertNil(model.state.rootContext)
    XCTAssertEqual(model.state.directoryState, .unavailable(.remoteRepository))
  }

  func testPaneWithoutAFolderIsEmptyInsteadOfBorrowingTheLastTerminal() async throws {
    let browser = PaneContentRecord(id: "browser", displayIndex: 5, kind: .browser, fallbackTitle: "Browser")
    let store = makeStore(records: [browser])

    await reconcile(store, context(selected: pane(browser), last: terminal("terminal", cwd: "/work")))

    let model = try XCTUnwrap(store.model(for: tabID))
    XCTAssertNil(model.state.rootContext)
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
