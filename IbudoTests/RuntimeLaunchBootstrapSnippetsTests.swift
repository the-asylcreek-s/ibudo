import AppKit
import GRDB
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoStorage

@MainActor
final class RuntimeLaunchBootstrapSnippetsTests: XCTestCase {
  func testRuntimeLoadsSnippetSnapshotFromStore() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    let first = try store.create(
      id: "deploy",
      draft: SnippetDraft(title: "Deploy", body: "kubectl apply"),
      at: Date(timeIntervalSince1970: 1)
    )
    let second = try store.create(
      id: "status",
      draft: SnippetDraft(title: "Status", body: "git status"),
      at: Date(timeIntervalSince1970: 2)
    )

    let runtime = try Self.runtime(database: database)

    XCTAssertEqual(runtime.snippetsLoadState, .idle)
    XCTAssertEqual(runtime.snippets, [second, first])
  }

  func testOpeningSnippetsSidebarDoesNotWaitForInitialSnippetLoad() async throws {
    let loader = SuspendedSnippetLoader()
    let loadedSnippet = try Snippet(
      id: "async",
      title: "Async",
      body: "loaded later",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let runtime = try Self.runtime(
      database: Self.migratedSnippetsDatabase(),
      snippetLoader: { try await loader.load() },
      waitForInitialSnippetLoad: false
    )

    XCTAssertEqual(runtime.snippetsLoadState, .loading)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.toggle_snippets_sidebar"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_snippets_sidebar"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)

    let loaderReceivedRequest = await loader.waitForRequest()
    XCTAssertTrue(loaderReceivedRequest)
    await loader.finish([loadedSnippet])
    let loadedSnippets = await waitUntil {
      runtime.snippetsLoadState == .idle && runtime.snippets == [loadedSnippet]
    }
    XCTAssertTrue(loadedSnippets)
  }

  func testPaletteFindsSnippetsByTitleAndBodyAfterRuntimeLoad() async throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "deploy",
      draft: SnippetDraft(title: "Deploy", body: "kubectl apply"),
      at: Date(timeIntervalSince1970: 1)
    )

    let runtime = try Self.runtime(database: database)
    runtime.commandPaletteController.open(context: runtime.currentActionContext())

    runtime.commandPaletteController.updateQuery("Deploy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(runtime.commandPaletteController.flatRows.map(\.id), ["snippet:deploy"])

    runtime.commandPaletteController.updateQuery("kubectl")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(runtime.commandPaletteController.flatRows.map(\.id), ["snippet:deploy"])
  }

  func testSnippetLoadFailureReachesPanelAndLeavesActionRowsSearchable() async throws {
    let database = try Self.migratedSnippetsDatabase()
    try Self.insertSnippetWithInvalidTimestamp(database)

    let runtime = try Self.runtime(database: database)

    XCTAssertEqual(runtime.snippets, [])
    guard case .failed(let message) = runtime.snippetsLoadState else {
      return XCTFail("Expected failed snippet load state.")
    }
    XCTAssertFalse(message.isEmpty)

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("Copy Action Context")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    XCTAssertTrue(
      runtime.commandPaletteController.flatRows.contains {
        $0.actionID == "diagnostics.copy_action_context"
      }
    )
  }

  func testCreateUpdateDeletePersistAndRefreshSnapshotAndPalette() async throws {
    let database = try Self.migratedSnippetsDatabase()
    let runtime = try Self.runtime(database: database)

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "snippet.create",
          payload: ["title": .string("Deploy"), "body": .string("kubectl apply")]
        ),
        context: ActionContextSnapshot(activePanelMode: .snippets)
      )
    )
    let createdID = try XCTUnwrap(runtime.snippets.first?.id)

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("kubectl")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.map(\.id),
      [
        "snippet:\(createdID.rawValue)"
      ])

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "snippet.update",
          payload: [
            "snippet_id": .string(createdID.rawValue),
            "title": .string("Deploy prod"),
            "body": .string("kubectl rollout status"),
          ]
        ),
        context: ActionContextSnapshot(activePanelMode: .snippets)
      )
    )
    XCTAssertEqual(runtime.snippets.first?.title, "Deploy prod")

    let deleteRequest = ActionRequest(
      id: "snippet.delete",
      payload: ["snippet_id": .string(createdID.rawValue)]
    )
    XCTAssertRequiresConfirmation(
      runtime.actionDispatcher.dispatch(
        deleteRequest,
        context: ActionContextSnapshot(activePanelMode: .snippets)
      )
    )
    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        deleteRequest,
        context: ActionContextSnapshot(activePanelMode: .snippets),
        confirmation: .confirmed(SnippetActionHandlers.deleteConfirmationID)
      )
    )
    XCTAssertEqual(runtime.snippets, [])
    XCTAssertEqual(try SnippetStore(database: database).listSnippets(), [])
  }

  func testFailingMutationsSurfaceFailureAndPreservePreviousRows() throws {
    let database = try Self.migratedSnippetsDatabase()
    let runtime = try Self.runtime(database: database)

    let createResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "snippet.create", payload: ["title": .string(""), "body": .string("x")]),
      context: ActionContextSnapshot(activePanelMode: .snippets)
    )
    XCTAssertFailure(createResult, diagnosticCode: "snippet_validation_failed")
    XCTAssertEqual(runtime.snippets, [])

    let store = SnippetStore(database: database)
    let snippet = try store.create(
      id: "existing",
      draft: SnippetDraft(title: "Existing", body: "body"),
      at: Date(timeIntervalSince1970: 1)
    )
    runtime.refreshSnippets()

    let updateResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "snippet.update",
        payload: [
          "snippet_id": .string(snippet.id.rawValue),
          "title": .string(""),
          "body": .string("body"),
        ]
      ),
      context: ActionContextSnapshot(activePanelMode: .snippets)
    )
    XCTAssertFailure(updateResult, diagnosticCode: "snippet_validation_failed")
    XCTAssertEqual(runtime.snippets, [snippet])
  }

  func testWrongOrEmptyDeleteConfirmationDoesNotDelete() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    let snippet = try store.create(
      id: "safe",
      draft: SnippetDraft(title: "Safe", body: "do not delete"),
      at: Date(timeIntervalSince1970: 1)
    )
    let runtime = try Self.runtime(database: database)
    let request = ActionRequest(id: "snippet.delete", payload: ["snippet_id": .string("safe")])

    XCTAssertFailure(
      runtime.actionDispatcher.dispatch(
        request,
        context: ActionContextSnapshot(activePanelMode: .snippets),
        confirmation: .confirmed("")
      ),
      diagnosticCode: "invalid_snippet_delete_confirmation"
    )
    XCTAssertFailure(
      runtime.actionDispatcher.dispatch(
        request,
        context: ActionContextSnapshot(activePanelMode: .snippets),
        confirmation: .confirmed("wrong")
      ),
      diagnosticCode: "invalid_snippet_delete_confirmation"
    )

    XCTAssertEqual(runtime.snippets, [snippet])
    XCTAssertEqual(try store.snippet(id: "safe"), snippet)
  }

  func testCopyWritesExactBodyThroughInjectedPasteboardClosure() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "multi",
      draft: SnippetDraft(title: "Multiline", body: "line 1\nline 2"),
      at: Date(timeIntervalSince1970: 1)
    )
    let pasteboard = CopiedTextRecorder()
    let runtime = try Self.runtime(database: database, copyToPasteboard: pasteboard.copy)

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("multi")]),
        context: runtime.currentActionContext()
      )
    )

    XCTAssertEqual(pasteboard.text, "line 1\nline 2")
  }

  func testPasteDeliversExactBodyToFocusedLocalTerminalPane() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "paste",
      draft: SnippetDraft(title: "Paste", body: "echo hello\n"),
      at: Date(timeIntervalSince1970: 1)
    )
    let board = makeTestPasteboard()
    let adapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let runtime = try Self.runtime(database: database, terminalAdapter: adapter, pasteboard: board)

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")]),
        context: runtime.currentActionContext()
      )
    )

    XCTAssertEqual(adapter.deliveredPasteTexts, ["echo hello\n"])
    XCTAssertEqual(adapter.pasteTargets, ["pane-1"])
  }

  func testPasteAppendsBodyToFocusedComposer() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "paste",
      draft: SnippetDraft(title: "Paste", body: "kubectl apply"),
      at: Date(timeIntervalSince1970: 1)
    )
    let board = makeTestPasteboard()
    let adapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let runtime = try Self.runtime(database: database, terminalAdapter: adapter, pasteboard: board)
    let tabID = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTabID)
    let sourceComment = try ComposerSourceComment(
      id: ComposerSourceCommentID("source-comment"),
      location: LocalFileLocation(path: "/workspace/Sources/App.swift", rootPath: "/workspace"),
      lineRange: ComposerSourceLineRange(startLine: 4, endLine: 6),
      selectedText: "let value = buildValue()",
      commentText: "Explain this value"
    )
    _ = runtime.selectedWorkspaceTabStore.addComposerSourceComment(sourceComment, for: tabID)
    _ = runtime.selectedWorkspaceTabStore.updateComposerDraftBody("Explain: ", for: tabID)
    var context = runtime.currentActionContext()
    context.composerFocused = true

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")]),
        context: context
      )
    )

    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.composerState.composerDraft.bodyText,
      "Explain: kubectl apply"
    )
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.composerState.composerDraft.sourceComments,
      [sourceComment]
    )
    XCTAssertEqual(adapter.deliveredPasteTexts, [])
  }

  func testPasteUnavailableForNonTerminalAndMissingFocus() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "paste",
      draft: SnippetDraft(title: "Paste", body: "echo hello"),
      at: Date(timeIntervalSince1970: 1)
    )
    let runtime = try Self.runtime(database: database)
    let request = ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")])

    XCTAssertUnavailable(
      runtime.actionDispatcher.dispatch(request, context: ActionContextSnapshot()),
      diagnosticCode: "missing_terminal_like_target"
    )
    XCTAssertUnavailable(
      runtime.actionDispatcher.dispatch(
        request,
        context: ActionContextSnapshot(
          keyboardOwnerPane: PaneActionContext(
            id: "pane-2",
            index: 1,
            kind: .browser,
            title: "Browser"
          ))
      ),
      diagnosticCode: "missing_terminal_like_target"
    )
  }

  func testPaletteSelectedSnippetDispatchesPasteWithOnlySnippetID() async throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "deploy",
      draft: SnippetDraft(title: "Deploy", body: "kubectl apply"),
      at: Date(timeIntervalSince1970: 1)
    )
    var dispatchedRequests: [ActionRequest] = []
    let runtime = try Self.runtime(
      database: database,
      postDispatchObserver: { request, _ in dispatchedRequests.append(request) }
    )

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("Deploy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()

    XCTAssertEqual(
      dispatchedRequests.last,
      ActionRequest(
        id: "snippet.paste",
        payload: ["snippet_id": .string("deploy")]
      ))
  }

  func testSnippetActionListRunsPasteCopyAndEditWithSnippetIDPayloads() async throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "deploy",
      draft: SnippetDraft(title: "Deploy", body: "kubectl apply\n"),
      at: Date(timeIntervalSince1970: 1)
    )
    let board = makeTestPasteboard()
    let terminalAdapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let pasteboard = CopiedTextRecorder()
    let editorIntent = SnippetEditorIntentRecorder()
    var dispatchedRequests: [ActionRequest] = []
    let runtime = try Self.runtime(
      database: database,
      copyToPasteboard: pasteboard.copy,
      terminalAdapter: terminalAdapter,
      pasteboard: board,
      postDispatchObserver: { request, _ in dispatchedRequests.append(request) },
      openSnippetEditor: editorIntent.open
    )

    await openDeployActionList(in: runtime)
    XCTAssertEqual(
      runtime.commandPaletteController.actionListActions.map(\.actionID),
      ["snippet.paste", "snippet.copy", "snippet.edit"]
    )
    XCTAssertEqual(runtime.commandPaletteController.actionListRow?.id, "snippet:deploy")

    runtime.commandPaletteController.selectActionListRow(0)
    runtime.commandPaletteController.runActionListSelected()

    await openDeployActionList(in: runtime)
    runtime.commandPaletteController.selectActionListRow(1)
    runtime.commandPaletteController.runActionListSelected()

    await openDeployActionList(in: runtime)
    runtime.commandPaletteController.selectActionListRow(2)
    runtime.commandPaletteController.runActionListSelected()

    XCTAssertEqual(
      dispatchedRequests,
      [
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("deploy")]),
        ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("deploy")]),
        ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("deploy")]),
      ])
    XCTAssertEqual(terminalAdapter.deliveredPasteTexts, ["kubectl apply\n"])
    XCTAssertEqual(terminalAdapter.pasteTargets, ["pane-1"])
    XCTAssertEqual(pasteboard.text, "kubectl apply\n")
    XCTAssertEqual(
      editorIntent.editor,
      SnippetsPanelEditor.editing("deploy", title: "Deploy", body: "kubectl apply\n")
    )
  }

  func testSnippetEditSendsPrefilledEditorIntent() throws {
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "edit",
      draft: SnippetDraft(title: "Edit me", body: "body text"),
      at: Date(timeIntervalSince1970: 1)
    )
    let editorIntent = SnippetEditorIntentRecorder()
    var workspaceTabMutations: [WorkspaceTabStoreMutationNotification] = []
    let runtime = try Self.runtime(
      database: database,
      workspaceTabMutationObserver: { workspaceTabMutations.append($0) },
      openSnippetEditor: editorIntent.open
    )
    runtime.selectedWorkspaceTabStore.showSidebarMode(
      .git, for: runtime.selectedWorkspaceTabStore.selectedTabID)
    runtime.selectedWorkspaceTabStore.toggleSidebarMode(
      .git, for: runtime.selectedWorkspaceTabStore.selectedTabID)

    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.activeMode, .git)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.isVisible, false)

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("edit")]),
        context: ActionContextSnapshot(activePanelMode: .snippets)
      )
    )

    XCTAssertEqual(
      editorIntent.editor,
      SnippetsPanelEditor.editing("edit", title: "Edit me", body: "body text")
    )
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(
      workspaceTabMutations.map(\.workspaceTabAction),
      [ActionRequest(id: "workspace_tab.show_snippets_sidebar")]
    )
  }

  func testSnippetEditStopsActiveFilesWatcherAfterDirectSidebarMutation() async throws {
    let directory = try snippetsRuntimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Self.migratedSnippetsDatabase()
    let store = SnippetStore(database: database)
    _ = try store.create(
      id: "edit",
      draft: SnippetDraft(title: "Edit me", body: "body text"),
      at: Date(timeIntervalSince1970: 1)
    )
    let watcher = SnippetRuntimeFileWatchStarter()
    let runtime = try Self.runtime(
      database: database,
      defaultTerminalCWD: directory.path,
      localFileWatchStarter: { scope in await watcher.start(scope) }
    )

    _ = runtime.selectedWorkspaceTabStore.showSidebarMode(
      PanelModeID.files,
      for: runtime.selectedWorkspaceTabStore.selectedTabID
    )
    await runtime.reconcileFileTreeRuntimes()
    await runtime.reconcileFileWatchSubscriptions()

    let started = await watcher.waitForStartedCount(1)
    XCTAssertEqual(started.count, 1)

    XCTAssertSucceeded(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("edit")]),
        context: runtime.currentActionContext()
      )
    )

    let stopped = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stopped.count, 1)
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.isVisible, true)
  }

  private static func runtime(
    database: AppDatabase,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { _ in },
    terminalAdapter: TerminalRuntimeAdapter? = nil,
    pasteboard: NSPasteboard = .general,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in },
    snippetLoader: SnippetRuntimeLoader? = nil,
    waitForInitialSnippetLoad: Bool = true,
    defaultTerminalCWD: String = "/repo",
    localFileWatchStarter:
      (@Sendable (LocalFileWatchScope) async -> any LocalFileWatchSubscription)? = nil
  ) throws -> IbudoRuntime {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      pasteboard: pasteboard,
      copyToPasteboard: copyToPasteboard,
      openSnippetEditor: openSnippetEditor,
      postDispatchObserver: postDispatchObserver,
      workspaceTabMutationObserver: workspaceTabMutationObserver,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: defaultTerminalCWD,
      terminalRuntimeAdapterFactory: { _, _, _ in
        terminalAdapter ?? RecordingPasteTerminalAdapter()
      },
      localFileWatchStarter: localFileWatchStarter,
      snippetLoader: snippetLoader,
      localSnippetStore: SnippetStore(database: database)
    )
    if waitForInitialSnippetLoad {
      runtime.refreshSnippets()
    }
    return runtime
  }

  private static func migratedSnippetsDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }

  private static func insertSnippetWithInvalidTimestamp(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO snippets (id, title, body, created_at, updated_at)
          VALUES ('broken', 'Broken', 'body', 'not-a-date', 'not-a-date')
          """
      )
    }
  }

  private func openDeployActionList(in runtime: IbudoRuntime) async {
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("Deploy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.openActionList()
  }
}

private actor SnippetRuntimeFileWatchStarter {
  private var started: [LocalFileWatchScope] = []
  private var stopped: [LocalFileWatchScope] = []

  func start(_ scope: LocalFileWatchScope) -> any LocalFileWatchSubscription {
    started.append(scope)
    return SnippetRuntimeFileWatchSubscription(scope: scope) { [weak self] scope in
      Task {
        await self?.stop(scope)
      }
    }
  }

  func waitForStartedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if started.count >= count {
        return started
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return started
  }

  func waitForStoppedCount(_ count: Int) async -> [LocalFileWatchScope] {
    for _ in 0..<50 {
      if stopped.count >= count {
        return stopped
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return stopped
  }

  private func stop(_ scope: LocalFileWatchScope) {
    stopped.append(scope)
  }
}

private final class SnippetRuntimeFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<LocalFileWatchItem>
  private let scope: LocalFileWatchScope
  private let stopHandler: @Sendable (LocalFileWatchScope) -> Void

  init(
    scope: LocalFileWatchScope,
    stopHandler: @escaping @Sendable (LocalFileWatchScope) -> Void
  ) {
    self.scope = scope
    self.stopHandler = stopHandler
    self.items = AsyncStream { _ in }
  }

  func stop() {
    stopHandler(scope)
  }
}

private func snippetsRuntimeTemporaryDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent(
      "ibudo-runtime-launch-bootstrap-snippets-\(UUID().uuidString)",
      isDirectory: true
    )
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

private actor SuspendedSnippetLoader {
  private var continuation: CheckedContinuation<[Snippet], Error>?

  func load() async throws -> [Snippet] {
    try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
    }
  }

  func waitForRequest() async -> Bool {
    let deadline = Date().addingTimeInterval(1)
    while Date() < deadline {
      if continuation != nil {
        return true
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return continuation != nil
  }

  func finish(_ snippets: [Snippet]) {
    continuation?.resume(returning: snippets)
    continuation = nil
  }
}

private func waitUntil(
  timeout: TimeInterval = 1,
  pollInterval: UInt64 = 10_000_000,
  condition: @escaping @MainActor () async -> Bool
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if await condition() {
      return true
    }
    try? await Task.sleep(nanoseconds: pollInterval)
  }
  return await condition()
}

@MainActor
final class RecordingPasteTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private(set) var pasteTargets: [PaneContentID] = []
  private(set) var deliveredPasteTexts: [String] = []
  private let pasteboard: NSPasteboard

  init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }

  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool {
    guard handles.contains(paneContentID),
      let text = pasteboard.string(forType: .string)
    else {
      return false
    }
    pasteTargets.append(paneContentID)
    deliveredPasteTexts.append(text)
    return true
  }
}

private func XCTAssertSucceeded(
  _ result: ActionDispatchResult,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .succeeded = result else {
    return XCTFail("Expected success, got \(result)", file: file, line: line)
  }
}

private func XCTAssertRequiresConfirmation(
  _ result: ActionDispatchResult,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .requiresConfirmation = result else {
    return XCTFail("Expected confirmation, got \(result)", file: file, line: line)
  }
}

private func XCTAssertFailure(
  _ result: ActionDispatchResult,
  diagnosticCode: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .failed(let failure) = result else {
    return XCTFail("Expected failure, got \(result)", file: file, line: line)
  }
  XCTAssertEqual(failure.diagnostic.diagnosticCode, diagnosticCode, file: file, line: line)
}

private func XCTAssertUnavailable(
  _ result: ActionDispatchResult,
  diagnosticCode: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .unavailable(let unavailable) = result else {
    return XCTFail("Expected unavailable, got \(result)", file: file, line: line)
  }
  XCTAssertEqual(unavailable.diagnosticCode, diagnosticCode, file: file, line: line)
}

private final class CopiedTextRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var copiedText: String?

  var text: String? {
    lock.lock()
    defer { lock.unlock() }
    return copiedText
  }

  func copy(_ text: String) {
    lock.lock()
    copiedText = text
    lock.unlock()
  }
}

@MainActor
private final class SnippetEditorIntentRecorder {
  private(set) var editor: SnippetsPanelEditor?

  func open(_ snippet: Snippet) {
    editor = .editing(snippet.id, title: snippet.title, body: snippet.body)
  }
}
