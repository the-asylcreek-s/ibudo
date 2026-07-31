import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellSnippetsPanelTests: XCTestCase {
  func testFilterMatchesTitleAndBodyCaseInsensitively() throws {
    let model = SnippetsPanelModel(snippets: try snippets())

    XCTAssertEqual(model.filteredSnippets(query: "DEPLOY").map(\.id), ["deploy"])
    XCTAssertEqual(model.filteredSnippets(query: "kube").map(\.id), ["deploy"])
    XCTAssertEqual(model.filteredSnippets(query: "git").map(\.id), ["status"])
    XCTAssertEqual(model.filteredSnippets(query: "missing"), [])
  }

  func testEmptyPanelShowsCompactCreateState() {
    let model = SnippetsPanelModel(snippets: [])

    XCTAssertTrue(model.isEmpty)
    XCTAssertEqual(model.emptyStateTitle, "No snippets")
    XCTAssertEqual(model.emptyStateActionTitle, "Create")
    XCTAssertEqual(model.content(query: ""), .empty(title: "No snippets", actionTitle: "Create"))
  }

  func testFailedLoadStateOverridesEmptyCreateState() {
    let model = SnippetsPanelModel(snippets: [], loadState: .failed("Snippet loading failed."))

    XCTAssertEqual(model.content(query: ""), .failed("Snippet loading failed."))
  }

  func testCreateSaveDispatchesSnippetCreateWithDraft() {
    var state = SnippetsPanelState()
    let recorder = SnippetsPanelDispatchRecorder()

    state.beginCreate()
    state.updateDraft(title: "Deploy", body: "kubectl apply")
    state.save(
      model: SnippetsPanelModel(snippets: []),
      dispatch: recorder.dispatch,
      refresh: recorder.refresh
    )

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(
          id: "snippet.create",
          payload: ["title": .string("Deploy"), "body": .string("kubectl apply")]
        )
      ]
    )
    XCTAssertEqual(recorder.confirmations, [.none])
    XCTAssertEqual(recorder.refreshCount, 1)
    XCTAssertNil(state.editor)
    XCTAssertNil(state.failureMessage)
  }

  func testEditRowDispatchesSnippetEditAndOpensPrefilledEditorOnSuccess() throws {
    var state = SnippetsPanelState()
    let model = SnippetsPanelModel(snippets: try snippets())
    let recorder = SnippetsPanelDispatchRecorder()

    state.editSnippet("deploy", model: model, dispatch: recorder.dispatch)

    XCTAssertEqual(
      recorder.requests,
      [ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("deploy")])]
    )
    XCTAssertEqual(state.selectedSnippetID, "deploy")
    XCTAssertEqual(
      state.editor, SnippetsPanelEditor.editing("deploy", title: "Deploy", body: "kubectl apply"))
  }

  func testEditSaveDispatchesSnippetUpdateWithSnippetIDAndDraft() throws {
    var state = SnippetsPanelState()
    let model = SnippetsPanelModel(snippets: try snippets())
    let recorder = SnippetsPanelDispatchRecorder()

    state.editSnippet("deploy", model: model, dispatch: recorder.dispatch)
    state.updateDraft(title: "Deploy prod", body: "kubectl apply -n prod")
    state.save(model: model, dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(
      recorder.requests.suffix(1),
      [
        ActionRequest(
          id: "snippet.update",
          payload: [
            "snippet_id": .string("deploy"),
            "title": .string("Deploy prod"),
            "body": .string("kubectl apply -n prod"),
          ]
        )
      ]
    )
    XCTAssertEqual(recorder.refreshCount, 1)
    XCTAssertNil(state.editor)
  }

  func testDeleteDispatchRequiresConfirmationAndClearsSelectionAfterConfirmedSuccess() throws {
    var state = SnippetsPanelState(
      selectedSnippetID: "deploy",
      editor: .editing("deploy", title: "Deploy", body: "kubectl apply"))
    let model = SnippetsPanelModel(snippets: try snippets())
    let recorder = SnippetsPanelDispatchRecorder(results: [
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "delete-snippet",
          title: "Delete Snippet",
          message: "Delete this snippet?",
          destructive: true
        )
      ),
      .succeeded(ActionDispatchReceipt(actionID: "snippet.delete")),
    ])

    state.deleteSnippet("deploy", model: model, dispatch: recorder.dispatch)
    XCTAssertEqual(state.pendingDeleteConfirmation?.snippetID, "deploy")
    XCTAssertEqual(recorder.confirmations, [.none])

    state.confirmDelete(dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(id: "snippet.delete", payload: ["snippet_id": .string("deploy")]),
        ActionRequest(id: "snippet.delete", payload: ["snippet_id": .string("deploy")]),
      ]
    )
    XCTAssertEqual(recorder.confirmations, [.none, .confirmed("delete-snippet")])
    XCTAssertNil(state.selectedSnippetID)
    XCTAssertNil(state.editor)
    XCTAssertNil(state.pendingDeleteConfirmation)
    XCTAssertEqual(recorder.refreshCount, 1)
  }

  func testConfirmedDeleteFailureClearsPendingConfirmationAndShowsFailure() throws {
    let model = SnippetsPanelModel(snippets: try snippets())
    let recorder = SnippetsPanelDispatchRecorder(results: [
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "delete-snippet",
          title: "Delete Snippet",
          message: "Delete this snippet?",
          destructive: true
        )
      ),
      failed("snippet.delete", "Delete failed."),
    ])
    var state = SnippetsPanelState(selectedSnippetID: "deploy")

    state.deleteSnippet("deploy", model: model, dispatch: recorder.dispatch)
    state.confirmDelete(dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(state.selectedSnippetID, "deploy")
    XCTAssertNil(state.pendingDeleteConfirmation)
    XCTAssertEqual(state.failureMessage, "Delete failed.")
    XCTAssertEqual(recorder.refreshCount, 0)
    XCTAssertEqual(model.snippets, try snippets())
  }

  func testInvalidDraftPreservesEnteredTitleAndBody() {
    var state = SnippetsPanelState()
    let recorder = SnippetsPanelDispatchRecorder()

    state.beginCreate()
    state.updateDraft(title: "  ", body: "body")
    state.save(
      model: SnippetsPanelModel(snippets: []),
      dispatch: recorder.dispatch,
      refresh: recorder.refresh
    )

    XCTAssertEqual(state.editor?.title, "  ")
    XCTAssertEqual(state.editor?.body, "body")
    XCTAssertEqual(state.failureMessage, "Title is required.")
    XCTAssertTrue(recorder.requests.isEmpty)
  }

  func testFailingCreateAndUpdatePreserveDraftAndRows() throws {
    let originalRows = try snippets()
    let model = SnippetsPanelModel(snippets: originalRows)
    let recorder = SnippetsPanelDispatchRecorder(results: [
      failed("snippet.create", "Create failed."),
      failed("snippet.update", "Update failed."),
    ])
    var createState = SnippetsPanelState()
    createState.beginCreate()
    createState.updateDraft(title: "New", body: "body")

    createState.save(model: model, dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(createState.editor?.title, "New")
    XCTAssertEqual(createState.editor?.body, "body")
    XCTAssertEqual(createState.failureMessage, "Create failed.")
    XCTAssertEqual(model.snippets, originalRows)

    var updateState = SnippetsPanelState(editor: .editing("deploy", title: "Old", body: "old"))
    updateState.updateDraft(title: "Changed", body: "changed")

    updateState.save(model: model, dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(updateState.editor?.title, "Changed")
    XCTAssertEqual(updateState.editor?.body, "changed")
    XCTAssertEqual(updateState.failureMessage, "Update failed.")
    XCTAssertEqual(model.snippets, originalRows)
  }

  func testFailingDeleteLeavesRowsUnchanged() throws {
    let originalRows = try snippets()
    let model = SnippetsPanelModel(snippets: originalRows)
    let recorder = SnippetsPanelDispatchRecorder(results: [
      failed("snippet.delete", "Delete failed.")
    ])
    var state = SnippetsPanelState(selectedSnippetID: "deploy")

    state.deleteSnippet(
      "deploy", model: model, dispatch: recorder.dispatch, refresh: recorder.refresh)

    XCTAssertEqual(model.snippets, originalRows)
    XCTAssertEqual(state.selectedSnippetID, "deploy")
    XCTAssertEqual(state.failureMessage, "Delete failed.")
  }

  func testPasteAndCopyDispatchOnlySnippetID() throws {
    var state = SnippetsPanelState()
    let model = SnippetsPanelModel(snippets: try snippets())
    let recorder = SnippetsPanelDispatchRecorder()

    state.pasteSnippet("deploy", model: model, dispatch: recorder.dispatch)
    state.copySnippet("status", model: model, dispatch: recorder.dispatch)

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(id: "snippet.paste", payload: ["snippet_id": .string("deploy")]),
        ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("status")]),
      ]
    )
    XCTAssertEqual(state.selectedSnippetID, "status")
  }

  func testSelectionFeedsActionContextWithoutStorageDependency() {
    var state = SnippetsPanelState()

    state.selectSnippet("deploy")

    var context = ActionContextSnapshot(activePanelMode: .snippets)
    state.applySelection(to: &context)
    XCTAssertEqual(context.selectedPanelItemID, "deploy")
  }

  func testDispatchingSelectionFeedsSelectedSnippetIntoActionContext() {
    var state = SnippetsPanelState()
    var capturedContext: ActionContextSnapshot?

    state.selectSnippet("deploy")

    let result = state.dispatchingSelection(
      ActionRequest(id: "snippet.copy", payload: ["snippet_id": .string("deploy")]),
      confirmation: .none,
      baseContext: ActionContextSnapshot(activePanelMode: .snippets)
    ) { _, context, _ in
      capturedContext = context
      return .succeeded(ActionDispatchReceipt(actionID: "snippet.copy"))
    }

    XCTAssertSucceeded(result)
    XCTAssertEqual(capturedContext?.selectedPanelItemID, "deploy")
  }

  func testSnippetsEntrypointDispatchesToggleSidebarAction() {
    let recorder = SnippetsPanelDispatchRecorder()
    let entrypoint = SnippetsSidebarEntrypoint()

    entrypoint.toggle(dispatch: recorder.dispatchWithoutConfirmation)

    XCTAssertEqual(
      recorder.requests,
      [ActionRequest(id: "workspace_tab.toggle_snippets_sidebar")]
    )
  }

  func testFilesEntrypointDispatchesToggleSidebarAction() {
    let recorder = SnippetsPanelDispatchRecorder()
    let entrypoint = FilesSidebarEntrypoint()

    entrypoint.toggle(dispatch: recorder.dispatchWithoutConfirmation)

    XCTAssertEqual(
      recorder.requests,
      [ActionRequest(id: "workspace_tab.toggle_files_sidebar")]
    )
  }

  func testGitEntrypointDispatchesToggleSidebarAction() {
    let recorder = SnippetsPanelDispatchRecorder()
    let entrypoint = GitSidebarEntrypoint()

    entrypoint.toggle(dispatch: recorder.dispatchWithoutConfirmation)

    XCTAssertEqual(
      recorder.requests,
      [ActionRequest(id: "workspace_tab.toggle_git_sidebar")]
    )
  }

  func testRightSidebarRendersSnippetsOnlyWhenSelectedTabSidebarIsVisibleAndActive() {
    XCTAssertTrue(
      RightSidebarPresentationState(activeMode: .snippets, isVisible: true)
        .rendersSnippetsPanel(activeMode: .snippets)
    )
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .snippets, isVisible: false)
        .rendersSnippetsPanel(activeMode: .snippets)
    )
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .files, isVisible: true)
        .rendersSnippetsPanel(activeMode: .snippets)
    )
  }

  func testRightSidebarRendersGitOnlyWhenSelectedTabSidebarIsVisibleAndActive() {
    XCTAssertFalse(
      RightSidebarPresentationState()
        .rendersGitPanel(activeMode: .git)
    )
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .files, isVisible: true)
        .rendersGitPanel(activeMode: .git)
    )
    XCTAssertTrue(
      RightSidebarPresentationState(activeMode: .git, isVisible: true)
        .rendersGitPanel(activeMode: .git)
    )
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .git, isVisible: true)
        .rendersGitPanel(activeMode: .files)
    )
  }

  func testRightSidebarDefaultPresentationKeepsInspectorClosed() {
    let state = RightSidebarPresentationState()

    XCTAssertNil(state.presentedMode(localMode: .files, localInspectorPresented: false))
    XCTAssertFalse(
      state.isInspectorPresented(localInspectorPresented: false, localMode: .files)
    )
    XCTAssertNil(state.presentedMode(localMode: .snippets, localInspectorPresented: true))
  }

  func testRightSidebarContainerSizingHonorsWindowBudget() {
    XCTAssertEqual(AppChromeStyle.rightSidebarMinimumWidth, 400)
    XCTAssertEqual(AppChromeStyle.rightSidebarIdealWidth, 400)
    XCTAssertEqual(AppChromeStyle.rightSidebarMaximumWidthBudget(windowWidth: 500), 300)
    XCTAssertEqual(
      AppChromeStyle.rightSidebarMaximumWidth(
        maximumBudget: 300
      ),
      AppChromeStyle.rightSidebarMinimumWidth
    )
    XCTAssertEqual(
      AppChromeStyle.rightSidebarMaximumWidth(
        maximumBudget: 1_200
      ),
      1_200
    )
    XCTAssertEqual(
      AppChromeStyle.rightSidebarMaximumWidth(
        maximumBudget: nil
      ),
      AppChromeStyle.rightSidebarMinimumWidth
    )
    XCTAssertNil(AppChromeStyle.rightSidebarMaximumWidthBudget(windowWidth: 0))
  }

  func testSidebarPresentationPrefersLocalDeferredModeOverRuntimeVisibleSnippets() {
    let runtimeSnippets = RightSidebarPresentationState(activeMode: .snippets, isVisible: true)

    XCTAssertEqual(
      runtimeSnippets.presentedMode(localMode: .ports, localInspectorPresented: true),
      .ports
    )
    XCTAssertEqual(
      runtimeSnippets.presentedMode(localMode: .snippets, localInspectorPresented: false),
      .snippets
    )
    XCTAssertEqual(
      runtimeSnippets.presentedMode(localMode: .git, localInspectorPresented: true),
      .snippets
    )
  }

  func testSidebarPresentationDoesNotKeepLocalSnippetsAfterRuntimeHidesIt() {
    let hiddenRuntimeSnippets = RightSidebarPresentationState(
      activeMode: .snippets, isVisible: false)

    XCTAssertNil(
      hiddenRuntimeSnippets.presentedMode(localMode: .snippets, localInspectorPresented: true)
    )
    XCTAssertFalse(
      hiddenRuntimeSnippets.isInspectorPresented(
        localInspectorPresented: true, localMode: .snippets)
    )
    XCTAssertEqual(
      hiddenRuntimeSnippets.presentedMode(localMode: .files, localInspectorPresented: true),
      .files
    )
  }

  func testRuntimeModeSelectionSwitchesMaskedRuntimeModeWithoutTogglingOff() {
    let runtimeSnippets = RightSidebarPresentationState(activeMode: .snippets, isVisible: true)
    let maskedByFiles = runtimeSnippets.snippetsSelectionTransition(
      localMode: .ports,
      localInspectorPresented: true
    )

    XCTAssertEqual(
      maskedByFiles,
      RightSidebarRuntimeModeSelectionTransition(
        localMode: .snippets,
        localInspectorPresented: false,
        dispatchesRuntimeToggle: false
      )
    )

    let maskedFiles = RightSidebarPresentationState(activeMode: .files, isVisible: true)
      .filesSelectionTransition(
        localMode: .ports,
        localInspectorPresented: true
      )
    XCTAssertFalse(maskedFiles.dispatchesRuntimeToggle)
    XCTAssertEqual(maskedFiles.localMode, .files)
    XCTAssertFalse(maskedFiles.localInspectorPresented)

    let presentedSnippets = runtimeSnippets.snippetsSelectionTransition(
      localMode: .snippets,
      localInspectorPresented: false
    )
    XCTAssertTrue(presentedSnippets.dispatchesRuntimeToggle)

    let hiddenSnippets = RightSidebarPresentationState(activeMode: .snippets, isVisible: false)
      .snippetsSelectionTransition(
        localMode: .ports,
        localInspectorPresented: true
      )
    XCTAssertTrue(hiddenSnippets.dispatchesRuntimeToggle)

    let runtimeGit = RightSidebarPresentationState(activeMode: .git, isVisible: true)
    let maskedGit = runtimeGit.runtimeModeSelectionTransition(
      for: .git,
      localMode: .ports,
      localInspectorPresented: true
    )
    XCTAssertEqual(
      maskedGit,
      RightSidebarRuntimeModeSelectionTransition(
        localMode: .git,
        localInspectorPresented: false,
        dispatchesRuntimeToggle: false
      )
    )
  }

  private func snippets() throws -> [Snippet] {
    [
      try snippet(id: "deploy", title: "Deploy", body: "kubectl apply"),
      try snippet(id: "status", title: "Status", body: "git status"),
    ]
  }

  private func snippet(id: SnippetID, title: String, body: String) throws -> Snippet {
    try Snippet(
      id: id,
      title: title,
      body: body,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
  }

  private func failed(_ actionID: ActionID, _ message: String) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: "test_failure"
        )
      )
    )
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
}

@MainActor
private final class SnippetsPanelDispatchRecorder {
  private var results: [ActionDispatchResult]
  private(set) var requests: [ActionRequest] = []
  private(set) var confirmations: [ActionDispatchConfirmation] = []
  private(set) var refreshCount = 0

  init(results: [ActionDispatchResult] = []) {
    self.results = results
  }

  func dispatch(
    _ request: ActionRequest,
    _ confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    requests.append(request)
    confirmations.append(confirmation)
    let result =
      results.isEmpty
      ? .succeeded(ActionDispatchReceipt(actionID: request.id))
      : results.removeFirst()
    return result
  }

  func dispatchWithoutConfirmation(_ request: ActionRequest) -> ActionDispatchResult {
    dispatch(request, .none)
  }

  func refresh() {
    refreshCount += 1
  }
}
