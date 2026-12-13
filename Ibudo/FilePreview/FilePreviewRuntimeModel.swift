import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import Observation

typealias FilePreviewRuntimeLoader =
  @Sendable (FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult

@MainActor
@Observable
final class FilePreviewRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var tabID: WorkspaceTabID
  private(set) var paneID: PaneContentID
  private(set) var context: FilePreviewPaneContext
  private(set) var generation: FilePreviewRequestGeneration = .initial
  private(set) var state: FilePreviewLoadState = .idle
  private(set) var content: LocalFilePreviewContent = .empty
  private(set) var readyResolutionForPendingRefresh: FilePreviewResolution?
  private(set) var selectedText: String?
  private(set) var currentRequestID: String?
  private(set) var isClosed = false
  /// Survives tab switches, which rebuild the pane view and its @State.
  @ObservationIgnored var textPresentationMode = FilePreviewTextPresentationMode.source
  @ObservationIgnored var wrapsTextLines = false
  /// Consumed when the first file watch attaches after a reconcile load so initial open loads once.
  @ObservationIgnored var skipNextWatchAttachRefresh = false

  // Pane bodies re-run on every shell change; re-indexing a large file's lines each time stalled them.
  @ObservationIgnored private var presentedText: IbudoAppShell.FilePreviewTextContent?
  @ObservationIgnored private var completedLoad: (state: FilePreviewLoadState, id: String)?
  @ObservationIgnored let loader: FilePreviewRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?

  var currentIdentity: FilePreviewRequestIdentity? {
    state.requestIdentity
  }

  var hasLoadedContent: Bool {
    if case .ready = state { return true }
    return false
  }

  var isLoading: Bool {
    if case .loading = state { return true }
    return false
  }

  init(
    workspaceID: WorkspaceID,
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    context: FilePreviewPaneContext,
    loader: @escaping FilePreviewRuntimeLoader,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.workspaceID = workspaceID
    self.tabID = tabID
    self.paneID = paneID
    self.context = context
    self.loader = loader
    self.traceRecorder = traceRecorder
  }

  @discardableResult
  func beginLoad(requestID: String = UUID().uuidString) -> FilePreviewRuntimeLoadRequest {
    let identity = FilePreviewRequestIdentity(
      workspaceID: workspaceID,
      tabID: tabID,
      paneID: paneID,
      location: context.location,
      generation: generation
    )
    currentRequestID = requestID
    if context.location.remote != nil {
      content = .empty
      readyResolutionForPendingRefresh = nil
    }
    state = .loading(identity)
    return FilePreviewRuntimeLoadRequest(requestID: requestID, identity: identity)
  }

  func presentedTextContent(
    _ text: String, availability: FilePreviewTextAvailability
  ) -> IbudoAppShell.FilePreviewTextContent {
    if let presentedText, presentedText.availability == availability, presentedText.hasText(text) {
      return presentedText
    }
    let content = IbudoAppShell.FilePreviewTextContent(text: text, availability: availability)
    presentedText = content
    return content
  }

  @discardableResult
  func load() async -> Bool {
    let request = beginLoad()
    let timingPath = context.location.local?.path ?? context.location.remote?.path
    let loadStarted = LinkTiming.previewLoadStarted(path: timingPath)
    let result = await loader(request)
    if result.interrupted || (Task.isCancelled && request.identity.location.local != nil) {
      if accepts(request) {
        let previous = result.interrupted ? nil : completedLoad
        state = previous?.state ?? .idle
        currentRequestID = previous?.id
      }
      return false
    }
    let applied = apply(result)
    if applied, let loadStarted {
      LinkTiming.previewLoaded(
        path: timingPath, since: loadStarted, state: String(describing: result.resolution))
    }
    return applied
  }

  @discardableResult
  func refresh() async -> Bool {
    await load()
  }

  func replaceContext(_ context: FilePreviewPaneContext) {
    guard contextAffectsLoad(context) else {
      updateContextWithoutReload(context)
      return
    }
    self.context = context
    generation = generation.next()
    currentRequestID = nil
    completedLoad = nil
    state = .idle
    content = .empty
    readyResolutionForPendingRefresh = nil
    selectedText = selectedText(from: content, selection: context.selection)
  }

  func updateContextWithoutReload(_ context: FilePreviewPaneContext) {
    guard !contextAffectsLoad(context) else {
      replaceContext(context)
      return
    }
    let metadata = context.metadata ?? self.context.metadata
    self.context = context
    self.context.metadata = metadata
    selectedText = selectedText(from: content, selection: context.selection)
  }

  func updateSelection(_ selection: FilePreviewSelection?) {
    context.selection = selection
    selectedText = selectedText(from: content, selection: selection)
  }

  func invalidateRemoteContext() {
    guard context.location.remote != nil else { return }
    let request = beginLoad()
    _ = apply(
      FilePreviewRuntimeLoadResult(
        request: request, resolution: .remoteUnavailable,
        metadata: context.metadata
          ?? FilePreviewPersistedMetadata(
            displayName: "Remote file", detectedType: .unsupported), content: .empty))
  }

  func close() {
    isClosed = true
    currentRequestID = nil
    completedLoad = nil
    state = .idle
    content = .empty
    readyResolutionForPendingRefresh = nil
    selectedText = nil
  }

  @discardableResult
  func apply(_ result: FilePreviewRuntimeLoadResult) -> Bool {
    guard accepts(result.request) else {
      traceStaleResult(result.request)
      return false
    }

    content = result.content
    context.metadata = result.metadata
    selectedText = selectedText(from: result.content, selection: context.selection)
    let identity = result.request.identity

    switch result.resolution {
    case .text, .image, .quickLookCandidate:
      state = .ready(result.resolution, identity)
      readyResolutionForPendingRefresh = result.resolution
    case .binary, .directory, .missing, .unreadable, .unsupported, .oversized, .remoteUnavailable,
      .remoteError:
      state = .failed(result.resolution, identity)
      readyResolutionForPendingRefresh = nil
    }

    completedLoad = (state, result.request.requestID)
    return true
  }

  func accepts(_ request: FilePreviewRuntimeLoadRequest) -> Bool {
    guard !isClosed, request.requestID == currentRequestID else {
      return false
    }
    guard let identity = state.requestIdentity else {
      return false
    }
    return identity.accepts(resultFor: request.identity)
  }

  func contextAffectsLoad(_ context: FilePreviewPaneContext) -> Bool {
    self.context.location != context.location
  }

  private func selectedText(from content: LocalFilePreviewContent, selection: FilePreviewSelection?)
    -> String?
  {
    guard case .text(let textContent) = content else {
      return nil
    }
    guard let selection, selection.start < selection.end else {
      return nil
    }
    guard
      let start = textContent.text.index(
        textContent.text.startIndex, offsetBy: selection.start, limitedBy: textContent.text.endIndex
      ),
      let end = textContent.text.index(
        textContent.text.startIndex, offsetBy: selection.end, limitedBy: textContent.text.endIndex),
      start < end
    else {
      return nil
    }
    let selectedText = String(textContent.text[start..<end])
    return selectedText.isEmpty ? nil : selectedText
  }

  private func traceStaleResult(_ request: FilePreviewRuntimeLoadRequest) {
    traceRecorder?.startSpan(
      name: "file.preview.stale_result_discarded",
      category: .asyncService,
      attributes: [
        "workspace.id": .string(request.identity.workspaceID.rawValue),
        "workspace_tab.id": .string(request.identity.tabID.rawValue),
        "pane.id": .string(request.identity.paneID.rawValue),
        "request.id": .string(request.requestID),
        "context.generation": .number(Double(request.identity.generation.rawValue)),
      ]
    ).finish()
  }
}
