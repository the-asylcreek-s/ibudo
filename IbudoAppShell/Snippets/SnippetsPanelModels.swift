import Foundation
import IbudoCommands
import IbudoCore
import Observation

public enum SnippetsPanelLoadState: Equatable, Sendable {
  case idle
  case loading
  case failed(String)
}

public struct RightSidebarRuntimeModeSelectionTransition: Equatable, Sendable {
  public let localMode: PanelModeID
  public let localInspectorPresented: Bool
  public let dispatchesRuntimeToggle: Bool

  public init(
    localMode: PanelModeID,
    localInspectorPresented: Bool,
    dispatchesRuntimeToggle: Bool
  ) {
    self.localMode = localMode
    self.localInspectorPresented = localInspectorPresented
    self.dispatchesRuntimeToggle = dispatchesRuntimeToggle
  }
}

public typealias RightSidebarSnippetsSelectionTransition =
  RightSidebarRuntimeModeSelectionTransition

public struct RightSidebarPresentationState: Equatable, Sendable {
  public var activeMode: PanelModeID
  public var isVisible: Bool

  public init(activeMode: PanelModeID = .files, isVisible: Bool = false) {
    self.activeMode = activeMode
    self.isVisible = isVisible
  }

  public func rendersSnippetsPanel(activeMode renderedMode: PanelModeID) -> Bool {
    isVisible && activeMode == .snippets && renderedMode == .snippets
  }

  public func rendersFilesPanel(activeMode renderedMode: PanelModeID) -> Bool {
    isVisible && activeMode == .files && renderedMode == .files
  }

  public func rendersGitPanel(activeMode renderedMode: PanelModeID) -> Bool {
    isVisible && activeMode == .git && renderedMode == .git
  }

  public func rendersActivityPanel(activeMode renderedMode: PanelModeID, isInspectorPresented: Bool) -> Bool {
    // Activity uses local presentation; the runtime sidebar may still point at another mode.
    isInspectorPresented && renderedMode == .activity
  }

  public func rendersSSHPanel(activeMode renderedMode: PanelModeID) -> Bool {
    isVisible && activeMode == .ssh && renderedMode == .ssh
  }

  public func isInspectorPresented(
    localInspectorPresented: Bool,
    localMode: PanelModeID
  ) -> Bool {
    presentedMode(localMode: localMode, localInspectorPresented: localInspectorPresented) != nil
  }

  public func presentedMode(
    localMode: PanelModeID,
    localInspectorPresented: Bool
  ) -> PanelModeID? {
    if localInspectorPresented {
      if localMode == .snippets || localMode == .git {
        return isVisible ? activeMode : nil
      }
      return localMode
    }

    return isVisible ? activeMode : nil
  }

  public func snippetsSelectionTransition(
    localMode: PanelModeID,
    localInspectorPresented: Bool
  ) -> RightSidebarSnippetsSelectionTransition {
    runtimeModeSelectionTransition(
      for: .snippets,
      localMode: localMode,
      localInspectorPresented: localInspectorPresented
    )
  }

  public func filesSelectionTransition(
    localMode: PanelModeID,
    localInspectorPresented: Bool
  ) -> RightSidebarRuntimeModeSelectionTransition {
    runtimeModeSelectionTransition(
      for: .files,
      localMode: localMode,
      localInspectorPresented: localInspectorPresented
    )
  }

  public func runtimeModeSelectionTransition(
    for mode: PanelModeID,
    localMode: PanelModeID,
    localInspectorPresented: Bool
  ) -> RightSidebarRuntimeModeSelectionTransition {
    let modeIsMasked =
      isVisible && activeMode == mode
      && presentedMode(localMode: localMode, localInspectorPresented: localInspectorPresented)
        != mode

    return RightSidebarRuntimeModeSelectionTransition(
      localMode: mode,
      localInspectorPresented: false,
      dispatchesRuntimeToggle: !modeIsMasked
    )
  }
}

public enum SnippetsPanelContent: Equatable, Sendable {
  case loading
  case failed(String)
  case empty(title: String, actionTitle: String)
  case rows([Snippet])
}

public struct SnippetsPanelModel: Equatable, Sendable {
  public let snippets: [Snippet]
  public let loadState: SnippetsPanelLoadState

  public var isEmpty: Bool {
    snippets.isEmpty
  }

  public let emptyStateTitle = "No snippets"
  public let emptyStateActionTitle = "Create"

  public init(snippets: [Snippet], loadState: SnippetsPanelLoadState = .idle) {
    self.snippets = snippets
    self.loadState = loadState
  }

  public func content(query: String) -> SnippetsPanelContent {
    switch loadState {
    case .loading:
      return .loading
    case .failed(let message):
      return .failed(message)
    case .idle:
      let rows = filteredSnippets(query: query)
      return rows.isEmpty
        ? .empty(title: emptyStateTitle, actionTitle: emptyStateActionTitle)
        : .rows(rows)
    }
  }

  public func filteredSnippets(query: String) -> [Snippet] {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedQuery.isEmpty else {
      return snippets
    }

    return snippets.filter {
      $0.title.localizedCaseInsensitiveContains(trimmedQuery)
        || $0.body.localizedCaseInsensitiveContains(trimmedQuery)
    }
  }

  public func snippet(id: SnippetID) -> Snippet? {
    snippets.first { $0.id == id }
  }

  public func createRequest(title: String, body: String) -> ActionRequest {
    ActionRequest(id: "snippet.create", payload: ["title": .string(title), "body": .string(body)])
  }

  public func pasteRequest(_ id: SnippetID) -> ActionRequest {
    snippetIDRequest("snippet.paste", id)
  }

  public func copyRequest(_ id: SnippetID) -> ActionRequest {
    snippetIDRequest("snippet.copy", id)
  }

  public func editRequest(_ id: SnippetID) -> ActionRequest {
    snippetIDRequest("snippet.edit", id)
  }

  public func updateRequest(_ id: SnippetID, title: String, body: String) -> ActionRequest {
    ActionRequest(
      id: "snippet.update",
      payload: [
        "snippet_id": .string(id.rawValue),
        "title": .string(title),
        "body": .string(body),
      ]
    )
  }

  public func deleteRequest(_ id: SnippetID) -> ActionRequest {
    snippetIDRequest("snippet.delete", id)
  }

  private func snippetIDRequest(_ actionID: ActionID, _ id: SnippetID) -> ActionRequest {
    ActionRequest(id: actionID, payload: ["snippet_id": .string(id.rawValue)])
  }
}

public enum SnippetsPanelEditor: Equatable, Sendable {
  case creating(title: String, body: String)
  case editing(SnippetID, title: String, body: String)

  public var title: String {
    switch self {
    case .creating(let title, _), .editing(_, let title, _):
      title
    }
  }

  public var body: String {
    switch self {
    case .creating(_, let body), .editing(_, _, let body):
      body
    }
  }

  var identity: String {
    switch self {
    case .creating:
      "creating"
    case .editing(let id, _, _):
      "editing:\(id.rawValue)"
    }
  }

  var editingSnippetID: SnippetID? {
    switch self {
    case .creating:
      nil
    case .editing(let id, _, _):
      id
    }
  }

  func updatingDraft(title: String, body: String) -> SnippetsPanelEditor {
    switch self {
    case .creating:
      .creating(title: title, body: body)
    case .editing(let id, _, _):
      .editing(id, title: title, body: body)
    }
  }
}

@MainActor
@Observable
public final class SnippetsPanelEditIntentState {
  public var editor: SnippetsPanelEditor?

  public init() {}

  public func open(_ snippet: Snippet) {
    editor = .editing(snippet.id, title: snippet.title, body: snippet.body)
  }

  public func openCreate() {
    editor = .creating(title: "", body: "")
  }

  public func clear() {
    editor = nil
  }
}

public struct SnippetsPanelPendingDeleteConfirmation: Equatable, Sendable {
  public let snippetID: SnippetID
  public let prompt: ActionConfirmationPrompt

  public init(snippetID: SnippetID, prompt: ActionConfirmationPrompt) {
    self.snippetID = snippetID
    self.prompt = prompt
  }
}

public struct SnippetsPanelState: Equatable, Sendable {
  public var query: String
  public var selectedSnippetID: SnippetID?
  public var editor: SnippetsPanelEditor?
  public var pendingDeleteConfirmation: SnippetsPanelPendingDeleteConfirmation?
  public var failureMessage: String?

  public init(
    query: String = "",
    selectedSnippetID: SnippetID? = nil,
    editor: SnippetsPanelEditor? = nil,
    pendingDeleteConfirmation: SnippetsPanelPendingDeleteConfirmation? = nil,
    failureMessage: String? = nil
  ) {
    self.query = query
    self.selectedSnippetID = selectedSnippetID
    self.editor = editor
    self.pendingDeleteConfirmation = pendingDeleteConfirmation
    self.failureMessage = failureMessage
  }

  public mutating func beginCreate() {
    editor = .creating(title: "", body: "")
    failureMessage = nil
  }

  public mutating func cancelEditor() {
    editor = nil
    failureMessage = nil
  }

  public mutating func updateDraft(title: String, body: String) {
    editor = (editor ?? .creating(title: "", body: "")).updatingDraft(title: title, body: body)
  }

  public mutating func selectSnippet(_ id: SnippetID) {
    selectedSnippetID = id
    failureMessage = nil
  }

  public mutating func openEditor(_ editor: SnippetsPanelEditor) {
    self.editor = editor
    selectedSnippetID = editor.editingSnippetID
    pendingDeleteConfirmation = nil
    failureMessage = nil
  }

  public mutating func pasteSnippet(
    _ id: SnippetID,
    model: SnippetsPanelModel,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    selectSnippet(id)
    finishNonMutatingDispatch(dispatch(model.pasteRequest(id), .none))
  }

  public mutating func copySnippet(
    _ id: SnippetID,
    model: SnippetsPanelModel,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    selectSnippet(id)
    finishNonMutatingDispatch(dispatch(model.copyRequest(id), .none))
  }

  public mutating func editSnippet(
    _ id: SnippetID,
    model: SnippetsPanelModel,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    selectSnippet(id)
    let result = dispatch(model.editRequest(id), .none)
    guard result.succeeded, let snippet = model.snippet(id: id) else {
      finishNonMutatingDispatch(result)
      return
    }
    editor = .editing(id, title: snippet.title, body: snippet.body)
  }

  public mutating func save(
    model: SnippetsPanelModel,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult,
    refresh: () -> Void = {}
  ) {
    guard let editor else {
      return
    }

    guard validate(title: editor.title, body: editor.body) else {
      return
    }

    let request: ActionRequest
    switch editor {
    case .creating(let title, let body):
      request = model.createRequest(title: title, body: body)
    case .editing(let id, let title, let body):
      request = model.updateRequest(id, title: title, body: body)
    }

    finishDraftDispatch(dispatch(request, .none), refresh: refresh)
  }

  public mutating func deleteSnippet(
    _ id: SnippetID,
    model: SnippetsPanelModel,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult,
    refresh: () -> Void = {}
  ) {
    selectSnippet(id)
    finishDeleteDispatch(id: id, result: dispatch(model.deleteRequest(id), .none), refresh: refresh)
  }

  public mutating func confirmDelete(
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult,
    refresh: () -> Void = {}
  ) {
    guard let pendingDeleteConfirmation else {
      return
    }

    let request = ActionRequest(
      id: "snippet.delete",
      payload: ["snippet_id": .string(pendingDeleteConfirmation.snippetID.rawValue)]
    )
    let confirmation = ActionDispatchConfirmation.confirmed(pendingDeleteConfirmation.prompt.id)
    finishDeleteDispatch(
      id: pendingDeleteConfirmation.snippetID,
      result: dispatch(request, confirmation),
      refresh: refresh
    )
  }

  public func applyingSelection(to context: ActionContextSnapshot) -> ActionContextSnapshot {
    var nextContext = context
    applySelection(to: &nextContext)
    return nextContext
  }

  public func dispatchingSelection(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation,
    baseContext: ActionContextSnapshot,
    dispatch: (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) ->
      ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(request, applyingSelection(to: baseContext), confirmation)
  }

  public func applySelection(to context: inout ActionContextSnapshot) {
    guard context.activePanelMode == .snippets else {
      return
    }
    context.selectedPanelItemID = selectedSnippetID?.rawValue
  }

  private mutating func validate(title: String, body: String) -> Bool {
    if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      failureMessage = "Title is required."
      return false
    }
    if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      failureMessage = "Body is required."
      return false
    }
    failureMessage = nil
    return true
  }

  private mutating func finishDraftDispatch(
    _ result: ActionDispatchResult,
    refresh: () -> Void
  ) {
    switch result {
    case .succeeded:
      editor = nil
      failureMessage = nil
      refresh()
    case .failed(let failure):
      failureMessage = failure.message
    case .unavailable(let unavailable):
      failureMessage = unavailable.reason
    case .requiresConfirmation:
      failureMessage = "Confirmation is not supported here."
    }
  }

  private mutating func finishDeleteDispatch(
    id: SnippetID,
    result: ActionDispatchResult,
    refresh: () -> Void
  ) {
    switch result {
    case .requiresConfirmation(let prompt):
      pendingDeleteConfirmation = SnippetsPanelPendingDeleteConfirmation(
        snippetID: id, prompt: prompt)
      failureMessage = nil
    case .succeeded:
      if selectedSnippetID == id {
        selectedSnippetID = nil
      }
      if editor?.editingSnippetID == id {
        editor = nil
      }
      pendingDeleteConfirmation = nil
      failureMessage = nil
      refresh()
    case .failed(let failure):
      pendingDeleteConfirmation = nil
      failureMessage = failure.message
    case .unavailable(let unavailable):
      pendingDeleteConfirmation = nil
      failureMessage = unavailable.reason
    }
  }

  private mutating func finishNonMutatingDispatch(_ result: ActionDispatchResult) {
    switch result {
    case .succeeded:
      failureMessage = nil
    case .failed(let failure):
      failureMessage = failure.message
    case .unavailable(let unavailable):
      failureMessage = unavailable.reason
    case .requiresConfirmation:
      failureMessage = "Confirmation is required."
    }
  }
}

public struct SnippetsSidebarEntrypoint: Equatable, Sendable {
  public init() {}

  public func toggle(dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(id: "workspace_tab.toggle_snippets_sidebar"))
  }
}

public struct FilesSidebarEntrypoint: Equatable, Sendable {
  public init() {}

  public func toggle(dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
  }
}

public struct GitSidebarEntrypoint: Equatable, Sendable {
  public init() {}

  public func toggle(dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar"))
  }
}

extension ActionDispatchResult {
  fileprivate var succeeded: Bool {
    if case .succeeded = self {
      return true
    }
    return false
  }
}
