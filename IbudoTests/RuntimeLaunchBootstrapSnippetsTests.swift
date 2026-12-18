import AppKit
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
  func testPaletteFindsSnippetsByTitleAndBodyAfterRuntimeLoad() async throws {
    let runtime = try await Self.runtime(snippets: [Self.deploy])
    runtime.commandPaletteController.open(context: runtime.currentActionContext())

    runtime.commandPaletteController.updateQuery("Deploy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(runtime.commandPaletteController.flatRows.map(\.id), ["snippet:deploy"])

    runtime.commandPaletteController.updateQuery("kubectl")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(runtime.commandPaletteController.flatRows.map(\.id), ["snippet:deploy"])
  }

  func testSnippetLoadFailureReachesPanelAndLeavesActionRowsSearchable() async throws {
    ServerSnippetsRuntime.retryDelayForTesting = .seconds(60)
    defer { ServerSnippetsRuntime.retryDelayForTesting = nil }
    let runtime = try await Self.runtime(listFailure: ServerServiceError.disconnected)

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

  func testCopyWritesExactBodyThroughInjectedPasteboardClosure() async throws {
    let multi = try Self.snippet("multi", title: "Multiline", body: "line 1\nline 2")
    let pasteboard = CopiedTextRecorder()
    let runtime = try await Self.runtime(snippets: [multi], copyToPasteboard: pasteboard.copy)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("multi")]),
      context: runtime.currentActionContext()
    )
    XCTAssertSucceeded(result)

    XCTAssertEqual(pasteboard.text, "line 1\nline 2")
  }

  func testPasteDeliversExactBodyToFocusedLocalTerminalPane() async throws {
    let paste = try Self.snippet("paste", title: "Paste", body: "echo hello\n")
    let board = makeTestPasteboard()
    let adapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let runtime = try await Self.runtime(
      snippets: [paste], terminalAdapter: adapter, pasteboard: board)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")]),
      context: runtime.currentActionContext()
    )
    XCTAssertSucceeded(result)

    XCTAssertEqual(adapter.deliveredPasteTexts, ["echo hello\n"])
    XCTAssertEqual(adapter.pasteTargets, ["pane-1"])
  }

  func testPasteAppendsBodyToFocusedComposer() async throws {
    let paste = try Self.snippet("paste", title: "Paste", body: "kubectl apply")
    let board = makeTestPasteboard()
    let adapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let runtime = try await Self.runtime(
      snippets: [paste], terminalAdapter: adapter, pasteboard: board)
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

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")]),
      context: context
    )
    XCTAssertSucceeded(result)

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

  func testPasteUnavailableForNonTerminalAndMissingFocus() async throws {
    let paste = try Self.snippet("paste", title: "Paste", body: "echo hello")
    let runtime = try await Self.runtime(snippets: [paste])
    let request = ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("paste")])

    let missingFocus = try await runtime.actionDispatcher.dispatchAsync(
      request, context: ActionContextSnapshot())
    XCTAssertUnavailable(missingFocus, diagnosticCode: "missing_terminal_like_target")
    let browserFocus = try await runtime.actionDispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(
        keyboardOwnerPane: PaneActionContext(
          id: "pane-2",
          index: 1,
          kind: .browser,
          title: "Browser"
        )))
    XCTAssertUnavailable(browserFocus, diagnosticCode: "missing_terminal_like_target")
  }

  func testPaletteSelectedSnippetDispatchesPasteWithOnlySnippetID() async throws {
    var dispatchedRequests: [ActionRequest] = []
    let runtime = try await Self.runtime(
      snippets: [Self.deploy],
      postDispatchObserver: { request, _ in dispatchedRequests.append(request) }
    )

    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("Deploy")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.runSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    XCTAssertEqual(
      dispatchedRequests.last,
      ActionRequest(
        id: "snippet.paste",
        payload: ["snippet_id": .string("deploy")]
      ))
  }

  func testSnippetActionListRunsPasteCopyAndEditWithSnippetIDPayloads() async throws {
    let deploy = try Self.snippet("deploy", title: "Deploy", body: "kubectl apply\n")
    let board = makeTestPasteboard()
    let terminalAdapter = RecordingPasteTerminalAdapter(pasteboard: board)
    let pasteboard = CopiedTextRecorder()
    let editorIntent = SnippetEditorIntentRecorder()
    var dispatchedRequests: [ActionRequest] = []
    let runtime = try await Self.runtime(
      snippets: [deploy],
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
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    await openDeployActionList(in: runtime)
    runtime.commandPaletteController.selectActionListRow(1)
    runtime.commandPaletteController.runActionListSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

    await openDeployActionList(in: runtime)
    runtime.commandPaletteController.selectActionListRow(2)
    runtime.commandPaletteController.runActionListSelected()
    await runtime.commandPaletteController.waitForPendingDispatchForTesting()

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

  func testSnippetEditSendsPrefilledEditorIntent() async throws {
    let edit = try Self.snippet("edit", title: "Edit me", body: "body text")
    let editorIntent = SnippetEditorIntentRecorder()
    var workspaceTabMutations: [WorkspaceTabStoreMutationNotification] = []
    let runtime = try await Self.runtime(
      snippets: [edit],
      workspaceTabMutationObserver: { workspaceTabMutations.append($0) },
      openSnippetEditor: editorIntent.open
    )
    runtime.selectedWorkspaceTabStore.showSidebarMode(
      .git, for: runtime.selectedWorkspaceTabStore.selectedTabID)
    runtime.selectedWorkspaceTabStore.toggleSidebarMode(
      .git, for: runtime.selectedWorkspaceTabStore.selectedTabID)

    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.activeMode, .git)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.isVisible, false)

    var context = runtime.currentActionContext()
    context.activePanelMode = .snippets
    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("edit")]),
      context: context
    )
    XCTAssertSucceeded(result)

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
    let edit = try Self.snippet("edit", title: "Edit me", body: "body text")
    let watcher = SnippetRuntimeFileWatchStarter()
    let runtime = try await Self.runtime(
      snippets: [edit],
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

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("edit")]),
      context: runtime.currentActionContext()
    )
    XCTAssertSucceeded(result)

    let stopped = await watcher.waitForStoppedCount(1)
    XCTAssertEqual(stopped.count, 1)
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.selectedTab?.sidebarState.isVisible, true)
  }

  private static var deploy: Snippet {
    get throws { try snippet("deploy", title: "Deploy", body: "kubectl apply") }
  }

  private static func snippet(_ id: String, title: String, body: String) throws -> Snippet {
    try Snippet(
      id: SnippetID(id), title: title, body: body,
      createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1))
  }

  private static func runtime(
    snippets: [Snippet] = [],
    listFailure: Error? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { _ in },
    terminalAdapter: TerminalRuntimeAdapter? = nil,
    pasteboard: NSPasteboard = .general,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in },
    defaultTerminalCWD: String = "/repo",
    localFileWatchStarter:
      (@Sendable (LocalFileWatchScope) async -> any LocalFileWatchSubscription)? = nil
  ) async throws -> IbudoRuntime {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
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
      snippetsService: SnippetRuntimeServiceFixture(snippets: snippets, listFailure: listFailure)
    )
    runtime.refreshSnippets()
    await SnippetRuntimeServiceFixture.waitForLoad(runtime)
    return runtime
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
