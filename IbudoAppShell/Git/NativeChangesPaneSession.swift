import AppKit
import Combine
import IbudoCore
import IbudoDiffRuntime
import SwiftUI

@MainActor
public struct NativeChangesPaneSessionFactory: DiffRendererRuntimeSessionCreating {
  private let intentConsumer: any DiffRendererIntentConsuming
  private let supportProvider: @MainActor (DiffRendererIdentity) -> NativeChangesPaneSupport?
  private let connectionProvider: @MainActor (String) -> (label: String, tooltip: String)?

  public init(intentConsumer: any DiffRendererIntentConsuming,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeChangesPaneSupport? = { _ in nil },
    connectionProvider: @escaping @MainActor (String) -> (label: String, tooltip: String)? = { _ in nil }) {
    self.intentConsumer = intentConsumer
    self.supportProvider = supportProvider
    self.connectionProvider = connectionProvider
  }

  public func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    NativeChangesPaneSession(paneID: paneID, intentConsumer: intentConsumer, supportProvider: supportProvider, connectionProvider: connectionProvider)
  }
}

@MainActor
final class NativeChangesPaneSession: DiffRendererRuntimeSession {
  let state: NativeChangesPaneState
  private let hosting: NativeChangesHostingView
  var hostView: NSView { hosting }
  var contentProcessTerminationHandler: (@MainActor () -> Void)?

  init(paneID: String, intentConsumer: any DiffRendererIntentConsuming,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeChangesPaneSupport? = { _ in nil },
    connectionProvider: @escaping @MainActor (String) -> (label: String, tooltip: String)? = { _ in nil }) {
    state = NativeChangesPaneState(paneID: paneID, intentConsumer: intentConsumer, supportProvider: supportProvider, connectionProvider: connectionProvider)
    hosting = NativeChangesHostingView(rootView: NativeChangesPaneView(state: state))
    hosting.identifier = NSUserInterfaceItemIdentifier("native-changes-pane")
    hosting.setAccessibilityIdentifier("native-changes-pane")
    hosting.setAccessibilityLabel("Changes")
  }

  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws {
    try state.install(document, identity: identity)
  }

  func updateChangesPane(_ document: DiffDocument) async throws {
    try state.update(document)
  }

  func replaceFile(_ file: DiffFile, in document: DiffDocument) async throws {
    guard document.files.contains(where: { $0 == file }) else {
      throw DiffRendererBridgeError.superseded
    }
    try state.update(document)
  }

  func activateFile(_ fileID: String) async throws {
    try state.activate(fileID)
  }

  func restore(_ hints: DiffRestoreHints) async throws {
    guard !state.released else { throw DiffRendererBridgeError.superseded }
    state.restore(hints)
  }

  func restoreHints() async -> DiffRestoreHints? {
    guard !state.released, let document = state.document else { return nil }
    return DiffRestoreHintValidator.validated(state.hints, in: document)
  }

  func setVisible(_ isVisible: Bool) {
    // SwiftUI can repeat visibility during layout; publish and suspend only on transitions.
    guard !state.released, state.isVisible != isVisible else { return }
    state.isVisible = isVisible
    hosting.isHidden = !isVisible
    if !isVisible { state.suspend() } else {
      state.refreshStatistics()
      state.prepareDisplayedFiles()
    }
  }

  func focus() -> DiffRendererFocusOutcome {
    guard !state.released, state.isVisible else { return .rejected }
    guard let window = hosting.window else { return .notAttached }
    if let responder = window.firstResponder as? NSView,
      responder === hosting || responder.isDescendant(of: hosting) { return .focused }
    return window.makeFirstResponder(hosting) ? .focused : .rejected
  }

  func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool {
    guard state.isVisible, !state.released, let window = state.commentEditorWindow else { return false }
    return event.window === window && window.firstResponder is NSTextView
  }

  func release() async {
    state.release()
    hosting.removeFromSuperview()
  }
}

private final class NativeChangesHostingView: NSHostingView<NativeChangesPaneView>, PaneOwnedTextInputResponder {
  override var acceptsFirstResponder: Bool { true }
}

@MainActor
final class NativeChangesPaneState: ObservableObject {
  let paneID: String
  let conflictPreview = GitSidebarDiffState()
  private let intentConsumer: any DiffRendererIntentConsuming
  private let supportProvider: @MainActor (DiffRendererIdentity) -> NativeChangesPaneSupport?
  private let connectionProvider: @MainActor (String) -> (label: String, tooltip: String)?
  @Published private(set) var support: NativeChangesPaneSupport?
  private var retainedPresentationSupport: NativeChangesPaneSupport?
  var presentationSupport: NativeChangesPaneSupport? { support ?? retainedPresentationSupport }
  @Published private(set) var document: DiffDocument?
  private(set) var identity: DiffRendererIdentity?
  @Published var isVisible = true
  @Published var expanded: Set<String> = []
  @Published var filterText = ""
  @Published var railVisible = true
  @Published var activation = 0
  var pendingScrollTarget: String?
  weak var commentEditorWindow: NSWindow?
  @Published var fileStatistics: [String: DiffStats] = [:]
  @Published var statisticsFailed = false
  var statisticsTask: Task<Void, Never>?
  var statisticsIdentity: DiffRendererIdentity?
  var statisticsEpoch = UUID()
  @Published var reviewed: [DiffLaneIdentity: [String: String]] = [:]
  @Published var isMarkingAllReviewed = false
  var reviewTask: Task<Void, Never>?
  var reviewEpoch = UUID()
  var reviewAcquiringPath: String?
  private var selectedFileID: String?
  private(set) var hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
  private(set) var released = false
  private var requestedFiles: Set<String> = []
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var revision = 0

  init(paneID: String, intentConsumer: any DiffRendererIntentConsuming,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeChangesPaneSupport? = { _ in nil },
    connectionProvider: @escaping @MainActor (String) -> (label: String, tooltip: String)? = { _ in nil }) {
    self.paneID = paneID
    self.intentConsumer = intentConsumer
    self.supportProvider = supportProvider
    self.connectionProvider = connectionProvider
  }

  var connectionMetadata: (label: String, tooltip: String)? { connectionProvider(paneID) }

  var orderedFiles: [DiffFile] { (document?.files ?? []).sorted { $0.displayPath < $1.displayPath } }

  var canStageOrUnstageAll: Bool {
    guard let support, support.canMutate, support.pendingFilePaths.isEmpty, !support.isBulkOperationPending,
      let workingTree = support.context.snapshot?.workingTree else { return false }
    return mode == .staged ? workingTree.hasStagedChanges : workingTree.hasUnstagedChanges
      && (!workingTree.hasConflicts || conflictPreview.allConflictsResolved(in: support.context))
  }

  var emptyStateTitle: String {
    guard document?.changesPane?.capabilities.availableSourceModes.count ?? 0 > 1 else { return "No changes" }
    if let snapshot = support?.context.snapshot,
      !snapshot.workingTree.changedFiles.contains(where: { !GitPanelModel.isIgnored($0) }) {
      return "Working tree is clean"
    }
    return mode == .staged ? "No staged changes" : "No unstaged changes"
  }

  var displayedFiles: [DiffFile] {
    guard let document else { return [] }
    guard document.files.count > GitSidebarDiffState.multiFileLimit else { return orderedFiles }
    let file = orderedFiles.first { $0.fileID == (selectedFileID ?? hints.focusedTarget?.fileID) }
      ?? orderedFiles.first { $0.displayPath == document.fileRail?.selectedPath?.rawValue }
      ?? orderedFiles.first
    return file.map { [$0] } ?? []
  }

  var canRead: Bool {
    guard isVisible, !released, support != nil else { return false }
    guard let phase = document?.changesPane?.phase else { return true }
    return phase == .ready || phase == .pending || phase == .refreshing || phase == .clean
  }

  var canComment: Bool {
    document?.capabilities.commentChip == true && (document?.changesPane?.phase == .ready || document?.changesPane?.phase == .pending || document?.changesPane?.phase == .refreshing)
  }

  func install(_ document: DiffDocument, identity: DiffRendererIdentity) throws {
    guard !released, identity.paneID == paneID,
      identity.documentID == document.documentID, identity.generation == document.generation
    else { throw DiffRendererBridgeError.superseded }
    let previousDisplayedFileID = displayedFiles.first?.fileID
    let changedSource = self.document?.sourceKey != document.sourceKey
    let changedMode = self.document.map { $0.changesPane?.sourceMode != document.changesPane?.sourceMode } ?? false
    if changedSource || self.document?.documentID != document.documentID
      || self.document?.changesPane?.repositoryID != document.changesPane?.repositoryID {
      retainedPresentationSupport = nil
    }
    if self.identity != identity {
      cancelTasks()
      suspendReview()
      suspendStatistics()
      requestedFiles.removeAll()
    }
    if changedSource || changedMode {
      commentEditorWindow = nil
    }
    if changedSource || changedMode { conflictPreview.stop() }
    self.identity = identity
    if changedSource {
      selectedFileID = nil
      filterText = document.fileRail?.filterText ?? ""
      fileStatistics.removeAll()
      let initial = document.files.first { $0.displayPath == document.fileRail?.selectedPath?.rawValue }
        ?? (document.files.count > GitSidebarDiffState.multiFileLimit ? document.files.sorted { $0.displayPath < $1.displayPath }.first : nil)
      expanded = changedMode && document.files.count <= GitSidebarDiffState.multiFileLimit ? [] : Set(initial.map { [$0.fileID] } ?? [])
      hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
    } else {
      expanded.formIntersection(document.files.map(\.fileID))
    }
    let previouslyReadable = canRead
    let previous = self.document
    self.document = document
    resolveSupport(identity)
    applyProjection(document)
    reconcileReview(previous: previous, becameReadable: !previouslyReadable && canRead)
    refreshStatistics()
    if document.files.count > GitSidebarDiffState.multiFileLimit, let file = displayedFiles.first {
      if changedSource || previousDisplayedFileID != file.fileID { expanded = [file.fileID] }
      else { expanded.formIntersection([file.fileID]) }
    }
    prepareDisplayedFiles()
  }

  func update(_ document: DiffDocument) throws {
    guard !released, let identity, identity.documentID == document.documentID,
      identity.generation == document.generation else { throw DiffRendererBridgeError.superseded }
    let previouslyReadable = canRead
    let previous = self.document
    self.document = document
    resolveSupport(identity)
    // Unloaded files may represent cancelled reads on the same accepted identity.
    // Runtime per-path tasks deduplicate any read that is still in flight.
    requestedFiles.formIntersection(document.files.filter { $0.loadState == .loading }.map(\.fileID))
    applyProjection(document)
    reconcileReview(previous: previous, becameReadable: !previouslyReadable && canRead)
    refreshStatistics()
    prepareDisplayedFiles()
  }

  private func resolveSupport(_ identity: DiffRendererIdentity) {
    support = supportProvider(identity)
    if let support {
      let sources = Dictionary(uniqueKeysWithValues: (document?.files ?? []).compactMap { file in
        support.provider.commentSession(support.context, file, 3).map { (file.fileID, $0.source) }
      })
      var provider = GitSidebarDiffProvider.unavailable
      // Keeps an image on screen through a refresh; a stale read is cancelled, not failed.
      provider.imageData = support.provider.imageData
      provider.commentSession = { _, file, contextLines in
        guard let source = sources[file.fileID] else { return nil }
        let document = source.document
        let retained = GitSidebarCommentSource(context: source.context,
          document: DiffDocument(documentID: document.documentID, sourceKey: document.sourceKey,
            generation: document.generation, files: [file], summary: document.summary,
            renderPolicy: document.renderPolicy, capabilities: document.capabilities),
          remoteTarget: source.remoteTarget, contextLines: contextLines)
        return GitSidebarCommentSession(source: retained, canMutate: false) { _ in .stalePreview }
      }
      retainedPresentationSupport = NativeChangesPaneSupport(context: support.context, provider: provider,
        sourceComments: support.sourceComments, canMutate: false, sourceLabel: support.sourceLabel,
        connectionLabel: support.connectionLabel, connectionTooltip: support.connectionTooltip,
        stageOrUnstageAll: { _ in "Changes are refreshing." })
    }
  }

  private func applyProjection(_ document: DiffDocument) {
    if let rail = document.fileRail {
      if filterText.trimmingCharacters(in: .whitespacesAndNewlines) != rail.filterText {
        filterText = rail.filterText
      }
      railVisible = rail.isVisible
    }
  }

  func activate(_ fileID: String) throws {
    guard !released, let file = document?.files.first(where: { $0.fileID == fileID }) else {
      throw DiffRendererBridgeError.superseded
    }
    if (document?.files.count ?? 0) > GitSidebarDiffState.multiFileLimit { expanded = [fileID] }
    else { expanded.insert(fileID) }
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(fileID: fileID, hunkID: nil, lineID: nil), selection: nil)
    selectedFileID = fileID
    pendingScrollTarget = fileID
    activation += 1
    requestFile(file)
  }

  func restore(_ restored: DiffRestoreHints) {
    guard let document, let valid = DiffRestoreHintValidator.validated(restored, in: document) else { return }
    hints = valid
    if let fileID = valid.focusedTarget?.fileID ?? valid.selection?.start.fileID,
      let file = document.files.first(where: { $0.fileID == fileID }) {
      selectedFileID = fileID
      if document.files.count > GitSidebarDiffState.multiFileLimit { expanded = [fileID] }
      else { expanded.insert(fileID) }
      requestFile(file)
    }
    let file = document.files.first { $0.fileID == (valid.focusedTarget?.fileID ?? valid.selection?.start.fileID) }
    let line = valid.focusedTarget?.lineID ?? valid.selection?.start.lineID
    let hunk = file?.hunks?.first { $0.lines.contains { $0.lineID == line } }
    pendingScrollTarget = valid.focusedTarget?.hunkID ?? hunk?.hunkID ?? file?.fileID
    activation += 1
  }

  func selected(_ file: DiffFile, selection: DiffSelectionAnchor?) {
    guard !released else { return }
    selectedFileID = file.fileID
    let line = selection?.start.lineID
    let hunk = file.hunks?.first(where: { $0.lines.contains(where: { $0.lineID == line }) })
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: file.fileID, hunkID: hunk?.hunkID, lineID: line), selection: selection)
  }

  func selectFile(_ path: RepositoryRelativePath) {
    guard let file = document?.files.first(where: { $0.displayPath == path.rawValue }) else { return }
    try? activate(file.fileID)
    send(.selectFile(DiffFileSelectionIntent(path: path, origin: .tree, revision: nextRevision())))
  }

  func toggle(_ file: DiffFile) {
    guard let path = RepositoryRelativePath(rawValue: file.displayPath) else { return }
    selectedFileID = file.fileID
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: file.fileID, hunkID: nil, lineID: nil), selection: nil)
    send(.selectFile(DiffFileSelectionIntent(path: path, origin: .native, revision: nextRevision())))
    if expanded.remove(file.fileID) == nil {
      if (document?.files.count ?? 0) > GitSidebarDiffState.multiFileLimit { expanded.removeAll() }
      expanded.insert(file.fileID)
      requestFile(file, retry: true)
    } else {
      clearRestorationFocus()
    }
  }

  func clearRestorationFocus() {
    hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
  }

  func prepareDisplayedFiles() {
    guard canRead else {
      requestedFiles.removeAll()
      return
    }
    displayedFiles.forEach(requestFile)
  }

  func requestFile(_ file: DiffFile) { requestFile(file, retry: false) }

  func requestFile(_ file: DiffFile, retry: Bool) {
    if isConflict(file), support?.provider.conflictFile != nil { return }
    let retryable = retry && file.fallback == .unavailable(reason: "git_changes_file_acquisition_failed")
    guard canRead, file.loadState == .unloaded || retryable, !requestedFiles.contains(file.fileID),
      let path = RepositoryRelativePath(rawValue: file.displayPath) else { return }
    requestedFiles.insert(file.fileID)
    send(.requestFileDiff(DiffFileDiffRequestIntent(path: path)))
  }

  func changeFilter(_ value: String) {
    guard let filter = try? DiffFileRailFilterState(filterText: value, origin: .tree, revision: nextRevision()) else { return }
    filterText = value
    send(.changeFileRailFilter(filter))
  }

  func toggleRail() {
    railVisible.toggle()
    send(.setChangesPaneFileRailVisibility(ChangesPaneFileRailVisibilityIntent(
      isVisible: railVisible, revision: nextRevision())))
  }

  func selectMode(_ mode: ChangesPaneDiffMode) {
    send(.selectChangesPaneSourceMode(ChangesPaneSourceModeIntent(mode: mode, revision: nextRevision())))
  }

  func send(_ intent: DiffRendererIntent) {
    guard !released, let identity else { return }
    let token = UUID()
    tasks[token] = Task { [weak self, intentConsumer] in
      guard !Task.isCancelled, self?.identity == identity else { return }
      await intentConsumer.consume(intent, identity: identity)
      self?.tasks.removeValue(forKey: token)
    }
  }

  func release() {
    suspend()
    released = true
    conflictPreview.stop()
    cancelTasks()
    document = nil
    support = nil
    retainedPresentationSupport = nil
    identity = nil
    requestedFiles.removeAll()
    expanded.removeAll()
  }

  private func cancelTasks() {
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
  }

  private func nextRevision() -> Int {
    revision += 1
    return revision
  }

  func suspend() {
    conflictPreview.suspend()
    requestedFiles.removeAll()
    suspendReview()
    suspendStatistics()
    commentEditorWindow = nil
    send(.setCommentEditorFocus(false))
  }

  func commentEditorChanged(_ window: NSWindow?) {
    commentEditorWindow = window
    send(.setCommentEditorFocus(window != nil))
  }
}
