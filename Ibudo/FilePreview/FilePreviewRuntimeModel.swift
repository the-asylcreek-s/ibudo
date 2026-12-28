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
  /// The load attempt in flight or last applied; changes on every load, even of identical bytes.
  private(set) var currentRequestID: String?
  /// Identifies what the pane shows. A refresh that finds the same file revision or the same text
  /// keeps it, so views keyed on it (open comment popovers, Quick Look) are not rebuilt.
  private(set) var contentID: String?
  private(set) var isClosed = false
  /// The last read failed, and the content on screen is from an earlier one.
  private(set) var refreshFailed = false
  /// Survives tab switches, which rebuild the pane view and its @State.
  @ObservationIgnored var textPresentationMode = FilePreviewTextPresentationMode.source
  @ObservationIgnored var wrapsTextLines = false
  @ObservationIgnored let pdfPosition = FilePreviewPDFPositionMemory()
  /// Set by a reconcile load until the first file watch attaches, which then skips its own read: the
  /// watch reads again at its baseline. The read on attach is for a watch that never answers (a stale
  /// SSH session, a folder that cannot be watched).
  @ObservationIgnored var skipNextWatchAttachRefresh = false

  // Pane bodies re-run on every shell change; re-indexing a large file's lines each time stalled
  // them.
  @ObservationIgnored private var presentedText: IbudoAppShell.FilePreviewTextContent?
  @ObservationIgnored private var completedLoad: (state: FilePreviewLoadState, id: String)?
  /// Loads whose result can still be shown, oldest first. Applying one drops it and all before it,
  /// so an older result never replaces a newer one.
  @ObservationIgnored private var pendingRequestIDs: [String] = []
  @ObservationIgnored let loader: FilePreviewRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private var contentRevision: String?
  /// Keeps a binary file's URL stable across refreshes.
  @ObservationIgnored private var scratch = FilePreviewScratch()

  var currentIdentity: FilePreviewRequestIdentity? {
    state.requestIdentity
  }

  var hasLoadedContent: Bool {
    if case .ready = state { return true }
    return false
  }

  /// What the pane shows: the ready resolution, or the previous one while a refresh loads.
  var presentedResolution: FilePreviewResolution? {
    if case .ready(let resolution, _) = state { return resolution }
    if isLoading { return readyResolutionForPendingRefresh }
    return nil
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
    pendingRequestIDs.append(requestID)
    state = .loading(identity)
    return FilePreviewRuntimeLoadRequest(
      requestID: requestID, identity: identity, scratchTicket: scratch.issueTicket())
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
      if request.requestID == currentRequestID, accepts(request) {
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
    resetContent()
    state = .idle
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

  func invalidateRemoteContext(refreshFailed: Bool = false) {
    guard context.location.remote != nil else { return }
    if keepLoadedContent() {
      if refreshFailed { self.refreshFailed = true }
      pendingRequestIDs = []
      return
    }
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
    resetContent()
    state = .idle
    selectedText = nil
  }

  private func keepLoadedContent() -> Bool {
    guard let completedLoad, case .ready = completedLoad.state else { return false }
    (state, currentRequestID) = (completedLoad.state, completedLoad.id)
    return true
  }

  private func resetContent() {
    completedLoad = nil
    refreshFailed = false
    pendingRequestIDs = []
    content = .empty
    readyResolutionForPendingRefresh = nil
    contentID = nil
    contentRevision = nil
    scratch = FilePreviewScratch()
    pdfPosition.displayState = nil
  }

  @discardableResult
  func apply(_ result: FilePreviewRuntimeLoadResult) -> Bool {
    let isReady =
      switch result.resolution {
      case .text, .image, .quickLookCandidate: true
      case .binary, .directory, .missing, .unreadable, .unsupported, .oversized, .remoteUnavailable,
        .remoteError:
        false
      }
    // An overtaken read may fail only because it was overtaken, so failures wait for the newest.
    guard accepts(result.request), isReady || result.request.requestID == currentRequestID else {
      traceStaleResult(result.request)
      return false
    }
    if let index = pendingRequestIDs.firstIndex(of: result.request.requestID) {
      pendingRequestIDs.removeFirst(index + 1)
    }
    // Content already read stays while its file cannot be reached.
    if result.unanswered || result.resolution == .remoteUnavailable
      || result.resolution == .remoteError, keepLoadedContent()
    {
      refreshFailed = true
      return false
    }
    refreshFailed = false

    if !isSameContent(as: result) { contentID = result.request.requestID }
    content = result.content
    contentRevision = result.contentRevision
    context.metadata = result.metadata
    selectedText = selectedText(from: result.content, selection: context.selection)
    let identity = result.request.identity

    state = isReady ? .ready(result.resolution, identity) : .failed(result.resolution, identity)
    readyResolutionForPendingRefresh = isReady ? result.resolution : nil

    completedLoad = (state, result.request.requestID)
    return true
  }

  /// The revision follows the file's mtime and ctime, so saving identical bytes changes it. Text is
  /// compared directly; other content stays tied to the revision.
  private func isSameContent(as result: FilePreviewRuntimeLoadResult) -> Bool {
    guard let revision = result.contentRevision, let previous = contentRevision else {
      return false
    }
    if revision == previous { return true }
    guard case .text = result.content else { return false }
    return result.content == content
  }

  /// True for the current load and for earlier ones not yet overtaken by a result, so their reads
  /// keep going.
  func accepts(_ request: FilePreviewRuntimeLoadRequest) -> Bool {
    guard !isClosed,
      request.isLinkedImage || request.requestID == currentRequestID
        || pendingRequestIDs.contains(request.requestID)
    else {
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
