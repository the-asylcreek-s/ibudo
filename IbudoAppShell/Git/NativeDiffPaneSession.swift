import AppKit
import Combine
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import SwiftUI

@MainActor
public struct NativeDiffPaneSessionFactory: DiffRendererRuntimeSessionCreating {
  private let intentConsumer: any DiffRendererIntentConsuming
  private let dispatch: @MainActor (ActionRequest) -> ActionDispatchResult
  private let supportProvider: @MainActor (DiffRendererIdentity) -> NativeDiffPaneSupport?
  private let scopeProvider: @MainActor (String) -> GitDiffScopeMenu?

  /// `dispatch` runs the toolbar's actions, so buttons and palette rows share one path.
  public init(intentConsumer: any DiffRendererIntentConsuming,
    dispatch: @escaping @MainActor (ActionRequest) -> ActionDispatchResult,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeDiffPaneSupport? = { _ in nil },
    scopeProvider: @escaping @MainActor (String) -> GitDiffScopeMenu? = { _ in nil }) {
    self.intentConsumer = intentConsumer
    self.dispatch = dispatch
    self.supportProvider = supportProvider
    self.scopeProvider = scopeProvider
  }

  public func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    NativeDiffPaneSession(paneID: paneID, intentConsumer: intentConsumer, dispatch: dispatch,
      supportProvider: supportProvider, scopeProvider: scopeProvider)
  }
}

@MainActor
final class NativeDiffPaneSession: DiffRendererRuntimeSession {
  let state: NativeDiffPaneState
  private let hosting: NativeDiffHostingView
  var hostView: NSView { hosting }
  var contentProcessTerminationHandler: (@MainActor () -> Void)?

  init(paneID: String, intentConsumer: any DiffRendererIntentConsuming,
    dispatch: @escaping @MainActor (ActionRequest) -> ActionDispatchResult,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeDiffPaneSupport? = { _ in nil },
    scopeProvider: @escaping @MainActor (String) -> GitDiffScopeMenu? = { _ in nil }) {
    state = NativeDiffPaneState(paneID: paneID, intentConsumer: intentConsumer, dispatch: dispatch,
      supportProvider: supportProvider, scopeProvider: scopeProvider)
    hosting = NativeDiffHostingView(rootView: NativeDiffPaneView(state: state))
    hosting.identifier = NSUserInterfaceItemIdentifier("native-diff-pane")
    hosting.setAccessibilityIdentifier("native-diff-pane")
    hosting.setAccessibilityLabel("Diff")
  }

  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws {
    try state.install(document, identity: identity)
  }

  func updateDiffPane(_ document: DiffDocument) async throws {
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

private final class NativeDiffHostingView: NSHostingView<NativeDiffPaneView>, PaneOwnedTextInputResponder {
  override var acceptsFirstResponder: Bool { true }
}

/// A document's paths and lane files, grouped once per document instead of filtered per lookup.
struct NativeDiffDocumentIndex {
  let orderedPaths: [String]
  let filesByPath: [String: [DiffFile]]

  init(_ document: DiffDocument?) {
    var grouped: [String: [DiffFile]] = [:]
    for file in document?.files ?? [] { grouped[file.displayPath, default: []].append(file) }
    // Staged lane first; commit and stash files have no lane.
    filesByPath = grouped.mapValues { $0.sorted { ($0.lane == .staged ? 0 : 1) < ($1.lane == .staged ? 0 : 1) } }
    orderedPaths = grouped.keys.sorted()
  }
}

private struct NativeDiffCommentSourceCache {
  struct Entry {
    let file: DiffFile
    let source: GitSidebarCommentSource?
  }
  let identity: DiffRendererIdentity
  let contextGeneration: Int
  let entries: [String: Entry]
}

@MainActor
final class NativeDiffPaneState: ObservableObject {
  let paneID: String
  let conflictPreview = GitSidebarDiffState()
  private let intentConsumer: any DiffRendererIntentConsuming
  let dispatch: @MainActor (ActionRequest) -> ActionDispatchResult
  private let supportProvider: @MainActor (DiffRendererIdentity) -> NativeDiffPaneSupport?
  private let scopeProvider: @MainActor (String) -> GitDiffScopeMenu?
  @Published private(set) var support: NativeDiffPaneSupport? { didSet { rowIndex = nil } }
  private var retainedPresentationSupport: NativeDiffPaneSupport?
  var presentationSupport: NativeDiffPaneSupport? { support ?? retainedPresentationSupport }

  @Published private(set) var document: DiffDocument? {
    didSet {
      documentIndex = nil
      rowIndex = nil
    }
  }
  private var documentIndex: NativeDiffDocumentIndex?
  /// Derived from `document` and `support`; both reset it when they change.
  var rowIndex: NativeDiffRowIndex?
  private var commentSources: NativeDiffCommentSourceCache?
  private(set) var identity: DiffRendererIdentity?
  @Published var isVisible = true
  /// Expanded paths; every lane of a path expands together.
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
  /// Viewed paths and the fingerprint of all their lanes when marked, per document source,
  /// so a scope switch never carries marks into another scope.
  @Published private var reviewedBySource: [String: [String: String]] = [:]
  var reviewed: [String: String] {
    get { reviewedBySource[document?.sourceKey ?? ""] ?? [:] }
    set { reviewedBySource[document?.sourceKey ?? ""] = newValue }
  }

  func clearAllReviewed() { reviewedBySource.removeAll() }
  @Published var isMarkingAllReviewed = false
  var reviewTask: Task<Void, Never>?
  var reviewEpoch = UUID()
  var reviewAcquiringPath: String?
  private var selectedPath: String?
  private(set) var hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
  private(set) var released = false
  private var requestedPaths: Set<String> = []
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var revision = 0

  init(paneID: String, intentConsumer: any DiffRendererIntentConsuming,
    dispatch: @escaping @MainActor (ActionRequest) -> ActionDispatchResult,
    supportProvider: @escaping @MainActor (DiffRendererIdentity) -> NativeDiffPaneSupport? = { _ in nil },
    scopeProvider: @escaping @MainActor (String) -> GitDiffScopeMenu? = { _ in nil }) {
    self.paneID = paneID
    self.intentConsumer = intentConsumer
    self.dispatch = dispatch
    self.supportProvider = supportProvider
    self.scopeProvider = scopeProvider
  }

  /// The scope menu; without a runtime provider it only labels the current source.
  var scope: GitDiffScopeMenu {
    let source = document?.diffPane?.capturedSource ?? .uncommitted
    guard var scope = scopeProvider(paneID) else {
      let count = rows.count
      return GitDiffScopeMenu(selection: source, uncommittedCount: { count }, commits: { .unavailable },
        canSelect: false) { _ in }
    }
    let selectSource = scope.select
    scope.select = { [dispatch] source in
      if source == .uncommitted {
        _ = dispatch(ActionRequest(id: "git.diff_pane.scope_uncommitted"))
      } else {
        selectSource(source)
      }
    }
    if isUncommittedSource {
      let count = rows.count
      scope.uncommittedCount = { count }
    } else if let document, document.diffPane?.capturedSource == scope.selection,
      [.clean, .ready, .refreshing, .pending].contains(document.diffPane?.phase)
    {
      let count = Self.orderedPaths(in: document).count
      scope.capturedFileCount = { count }
      scope.branch?.stats = GitBranchScopeControl.totalStats(of: document.files)
    }
    return scope
  }

  /// A document without a pane projection is a working-tree preview, as before captured sources existed.
  var isUncommittedSource: Bool { (document?.diffPane?.capturedSource ?? .uncommitted) == .uncommitted }

  var capabilities: GitDiffScopeCapabilities {
    (document?.diffPane?.capturedSource ?? .uncommitted).scopeCapabilities
  }

  /// One entry per path; a path's lane files render together under it.
  var orderedPaths: [String] { index.orderedPaths }

  private var index: NativeDiffDocumentIndex {
    if let documentIndex { return documentIndex }
    let built = NativeDiffDocumentIndex(document)
    documentIndex = built
    return built
  }

  static func orderedPaths(in document: DiffDocument?) -> [String] {
    var seen: Set<String> = []
    return (document?.files ?? []).map(\.displayPath).filter { seen.insert($0).inserted }.sorted()
  }

  /// A path's lane diffs, staged first; commit and stash files have no lane.
  func files(at path: String) -> [DiffFile] { index.filesByPath[path] ?? [] }

  private var exceedsMultiFileLimit: Bool { orderedPaths.count > GitSidebarDiffState.multiFileLimit }

  /// Stage all while anything is unstaged or untracked; otherwise the button unstages everything.
  var stagesAll: Bool { support?.context.snapshot?.workingTree.hasUnstagedChanges ?? true }

  var canStageOrUnstageAll: Bool {
    guard isUncommittedSource, let support, support.canMutate, support.pendingFilePaths.isEmpty,
      !support.isBulkOperationPending, let workingTree = support.context.snapshot?.workingTree else { return false }
    guard stagesAll else { return workingTree.hasStagedChanges }
    return workingTree.hasUnstagedChanges
      && (!workingTree.hasConflicts || conflictPreview.allConflictsResolved(in: support.context))
  }

  var emptyStateTitle: String {
    guard isUncommittedSource else { return "No changes" }
    if let snapshot = support?.context.snapshot,
      !snapshot.workingTree.changedFiles.contains(where: { !GitPanelModel.isIgnored($0) }) {
      return "Working tree is clean"
    }
    return "No uncommitted changes"
  }

  var displayedPaths: [String] {
    let paths = orderedPaths
    guard paths.count > GitSidebarDiffState.multiFileLimit else { return paths }
    let focusedPath = hints.focusedTarget.flatMap { target in
      document?.files.first { $0.fileID == target.fileID }?.displayPath
    }
    let path = [selectedPath, focusedPath, document?.fileRail?.selectedPath?.rawValue]
      .compactMap { $0 }.first(where: paths.contains) ?? paths.first
    return path.map { [$0] } ?? []
  }

  var canRead: Bool {
    guard isVisible, !released, support != nil else { return false }
    guard let phase = document?.diffPane?.phase else { return true }
    return phase == .ready || phase == .pending || phase == .refreshing || phase == .clean
  }

  var canComment: Bool {
    document?.capabilities.commentChip == true && (document?.diffPane?.phase == .ready || document?.diffPane?.phase == .pending || document?.diffPane?.phase == .refreshing)
  }

  func install(_ document: DiffDocument, identity: DiffRendererIdentity) throws {
    guard !released, identity.paneID == paneID,
      identity.documentID == document.documentID, identity.generation == document.generation
    else { throw DiffRendererBridgeError.superseded }
    let previousDisplayedPath = displayedPaths.first
    let changedSource = self.document?.sourceKey != document.sourceKey
    if changedSource || self.document?.documentID != document.documentID
      || self.document?.diffPane?.repositoryID != document.diffPane?.repositoryID {
      retainedPresentationSupport = nil
    }
    if self.identity != identity {
      cancelTasks()
      suspendReview()
      suspendStatistics()
      requestedPaths.removeAll()
    }
    if changedSource {
      commentEditorWindow = nil
      conflictPreview.stop()
    }
    self.identity = identity
    let paths = Self.orderedPaths(in: document)
    if changedSource {
      selectedPath = nil
      filterText = document.fileRail?.filterText ?? ""
      fileStatistics.removeAll()
      let initial = paths.first { $0 == document.fileRail?.selectedPath?.rawValue }
        ?? (paths.count > GitSidebarDiffState.multiFileLimit ? paths.first : nil)
      expanded = Set(initial.map { [$0] } ?? [])
      hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
    } else {
      expanded.formIntersection(paths)
    }
    let previouslyReadable = canRead
    let previous = self.document
    self.document = document
    resolveSupport(identity)
    applyProjection(document)
    reconcileReview(previous: previous, becameReadable: !previouslyReadable && canRead)
    refreshStatistics()
    if exceedsMultiFileLimit, let path = displayedPaths.first {
      if changedSource || previousDisplayedPath != path { expanded = [path] }
      else { expanded.formIntersection([path]) }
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
    requestedPaths.formIntersection(document.files.filter { $0.loadState == .loading }.map(\.displayPath))
    applyProjection(document)
    reconcileReview(previous: previous, becameReadable: !previouslyReadable && canRead)
    refreshStatistics()
    prepareDisplayedFiles()
  }

  private func resolveSupport(_ identity: DiffRendererIdentity) {
    support = supportProvider(identity)
    if let support {
      let sources = resolveCommentSources(support, identity: identity)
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
      retainedPresentationSupport = NativeDiffPaneSupport(context: support.context, provider: provider,
        sourceComments: support.sourceComments, canMutate: false,
        stageOrUnstageAll: { "The diff is refreshing." })
    }
  }

  /// Incremental file loads re-resolve support on the same identity; only files that changed get a new session.
  private func resolveCommentSources(_ support: NativeDiffPaneSupport,
    identity: DiffRendererIdentity) -> [String: GitSidebarCommentSource] {
    let generation = support.context.contextGeneration
    let previous = commentSources?.identity == identity && commentSources?.contextGeneration == generation
      ? commentSources?.entries ?? [:] : [:]
    var entries: [String: NativeDiffCommentSourceCache.Entry] = [:]
    for file in document?.files ?? [] {
      if let cached = previous[file.fileID], cached.file == file {
        entries[file.fileID] = cached
      } else {
        entries[file.fileID] = .init(file: file,
          source: support.provider.commentSession(support.context, file, 3)?.source)
      }
    }
    commentSources = NativeDiffCommentSourceCache(identity: identity, contextGeneration: generation, entries: entries)
    return entries.compactMapValues(\.source)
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
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(fileID: fileID, hunkID: nil, lineID: nil), selection: nil)
    activatePath(file.displayPath)
  }

  private func activatePath(_ path: String) {
    if exceedsMultiFileLimit { expanded = [path] }
    else { expanded.insert(path) }
    selectedPath = path
    pendingScrollTarget = path
    activation += 1
    requestPath(path)
  }

  func restore(_ restored: DiffRestoreHints) {
    guard let document, let valid = DiffRestoreHintValidator.validated(restored, in: document) else { return }
    hints = valid
    let file = document.files.first { $0.fileID == (valid.focusedTarget?.fileID ?? valid.selection?.start.fileID) }
    if let path = file?.displayPath {
      selectedPath = path
      if exceedsMultiFileLimit { expanded = [path] }
      else { expanded.insert(path) }
      requestPath(path)
    }
    let line = valid.focusedTarget?.lineID ?? valid.selection?.start.lineID
    let hunk = file?.hunks?.first { $0.lines.contains { $0.lineID == line } }
    pendingScrollTarget = valid.focusedTarget?.hunkID ?? hunk?.hunkID ?? file?.displayPath
    activation += 1
  }

  func selected(_ file: DiffFile, selection: DiffSelectionAnchor?) {
    guard !released else { return }
    selectedPath = file.displayPath
    let line = selection?.start.lineID
    let hunk = file.hunks?.first(where: { $0.lines.contains(where: { $0.lineID == line }) })
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: file.fileID, hunkID: hunk?.hunkID, lineID: line), selection: selection)
  }

  func selectFile(_ path: RepositoryRelativePath) {
    guard let file = files(at: path.rawValue).first else { return }
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(fileID: file.fileID, hunkID: nil, lineID: nil), selection: nil)
    activatePath(path.rawValue)
    send(.selectFile(DiffFileSelectionIntent(path: path, origin: .tree, revision: nextRevision())))
  }

  func toggle(_ path: String) {
    guard let relativePath = RepositoryRelativePath(rawValue: path), let file = files(at: path).first else { return }
    selectedPath = path
    hints = DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: file.fileID, hunkID: nil, lineID: nil), selection: nil)
    send(.selectFile(DiffFileSelectionIntent(path: relativePath, origin: .native, revision: nextRevision())))
    if expanded.remove(path) == nil {
      if exceedsMultiFileLimit { expanded.removeAll() }
      expanded.insert(path)
      requestPath(path, retry: true)
    } else {
      clearRestorationFocus()
    }
  }

  func clearRestorationFocus() {
    hints = DiffRestoreHints(focusedTarget: nil, selection: nil)
  }

  func prepareDisplayedFiles() {
    guard canRead else {
      requestedPaths.removeAll()
      return
    }
    displayedPaths.forEach { requestPath($0) }
  }

  /// One read loads every lane of the path.
  func requestPath(_ path: String, retry: Bool = false) {
    if isConflict(path: path), support?.provider.conflictFile != nil { return }
    let laneFiles = files(at: path)
    let needsRead = laneFiles.contains {
      $0.loadState == .unloaded
        || (retry && $0.fallback == .unavailable(reason: "git_diff_file_acquisition_failed"))
    }
    guard canRead, needsRead, !requestedPaths.contains(path),
      let relativePath = RepositoryRelativePath(rawValue: path) else { return }
    requestedPaths.insert(path)
    send(.requestFileDiff(DiffFileDiffRequestIntent(path: relativePath)))
  }

  func changeFilter(_ value: String) {
    guard let filter = try? DiffFileRailFilterState(filterText: value, origin: .tree, revision: nextRevision()) else { return }
    filterText = value
    send(.changeFileRailFilter(filter))
  }

  /// Runs a toolbar action through the dispatcher, the path the palette rows use.
  /// Returns a message to show when it did not run.
  func perform(_ actionID: ActionID) -> String? {
    switch dispatch(ActionRequest(id: actionID)) {
    case .succeeded, .requiresConfirmation: nil
    case .unavailable(let unavailable): unavailable.reason
    case .failed(let failure): failure.message
    }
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
    requestedPaths.removeAll()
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
    requestedPaths.removeAll()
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
