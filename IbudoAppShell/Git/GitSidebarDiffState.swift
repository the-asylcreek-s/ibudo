import CryptoKit
import Foundation
import IbudoCore
import Observation

public enum GitSidebarFileAction: CaseIterable, Sendable {
  case openPreview, copyPath, copyRelativePath, revealInFinder, openExternally

  var title: String {
    switch self {
    case .openPreview: "Open Preview"
    case .copyPath: "Copy Path"
    case .copyRelativePath: "Copy Relative Path"
    case .revealInFinder: "Reveal in Finder"
    case .openExternally: "Open Externally"
    }
  }

  public var isPathCopy: Bool { self == .copyPath || self == .copyRelativePath }

  public var requiresLocalFile: Bool { self == .revealInFinder || self == .openExternally }
}

public struct GitSidebarDiffProvider: Sendable {
  public var allowsViewerFiles = true
  public var allowsOwnerFilePreview = false
  /// Keeps diffs and Viewed marks while the panel is away; nil keeps them only as long as the panel.
  public var memory: GitSidebarDiffMemory?
  public var diagnose: @MainActor @Sendable (GitFocusedRepoContext, GitSidebarDiagnostic) -> Void = { _, _ in }
  /// Per-path counts summed over the path's uncommitted lanes.
  public var statistics: @MainActor @Sendable (GitFocusedRepoContext) async throws -> [String: DiffStats]
  public var file: @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile

  /// Previews changed binary images; nil shows the binary message.
  public var images: GitImagePreviewSource?

  public var contextFile: (@MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity, Int) async throws -> DiffFile)?

  public var syntaxHighlight: (@Sendable (String, String) async throws -> [NativeSyntaxToken])?

  public var commentSession: @MainActor @Sendable (GitFocusedRepoContext, DiffFile, Int) -> GitSidebarCommentSession? = { _, _, _ in nil }

  public var applyHunk: (@MainActor @Sendable (GitFocusedRepoContext, DiffFile, DiffHunk, DiffLine?) -> String?)?

  public var revert: (@MainActor @Sendable (GitFocusedRepoContext, [GitChangedFile]) -> String?)?

  public var conflictFile: (@MainActor @Sendable (GitFocusedRepoContext, String) async throws -> GitSidebarConflictPresentation)?
  public var conflictAction: (@MainActor @Sendable (GitFocusedRepoContext, GitConflictFileSnapshot, GitSidebarConflictAction) async throws -> GitSidebarConflictPresentation?)?
  public var reconcileConflictHistory: @MainActor @Sendable (GitFocusedRepoContext) -> Void = { _ in }

  public var performFileAction: @MainActor @Sendable (GitFocusedRepoContext, String, GitSidebarFileAction) -> String?

  /// Reads a read-only scope (a commit or branch) as one document with every file's hunks. The flag
  /// asks a branch read to compare snapshots directly.
  public var capturedDocument: (@MainActor @Sendable (GitFocusedRepoContext, CapturedDiffSource, Bool) async throws
    -> GitSidebarCapturedRead)?
  /// Reads a read-only scope's file again with the given context lines; the file is the document's.
  public var capturedContextFile: (@MainActor @Sendable (GitFocusedRepoContext, CapturedDiffSource, Bool, DiffFile, Int)
    async throws -> DiffFile)?
  /// Reads one file of a read-only scope that was listed without content, keeping the file's identity.
  public var capturedFile: (@MainActor @Sendable (GitFocusedRepoContext, CapturedDiffSource, Bool, DiffFile)
    async throws -> DiffFile)?
  /// Reads a read-only scope's image. The flag says the scope includes the working tree.
  public var capturedImage: (@MainActor @Sendable (GitFocusedRepoContext, DiffFile, Bool, GitImageVersion?)
    async throws -> GitImagePreviewRead)?
  /// Comments on a read-only scope's file, anchored to that scope's document.
  public var capturedCommentSession: @MainActor @Sendable (GitFocusedRepoContext, CapturedDiffSource, DiffDocument, DiffFile, Int)
    -> GitSidebarCommentSession? = { _, _, _, _, _ in nil }

  public init(
    statistics: @escaping @MainActor @Sendable (GitFocusedRepoContext) async throws -> [String: DiffStats],
    file: @escaping @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile,
    performFileAction: @escaping @MainActor @Sendable (GitFocusedRepoContext, String, GitSidebarFileAction) -> String? = { _, _, _ in "File actions are unavailable." }
  ) {
    self.statistics = statistics
    self.file = file
    self.performFileAction = performFileAction
  }

  public static let unavailable = Self(
    statistics: { _ in throw CancellationError() }, file: { _, _, _ in throw CancellationError() })
}

// Loaded pixels belong to a repository; pane generations still own requests and actions.
struct GitSidebarDiffPresentationIdentity: Hashable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let repositoryID: GitRepositoryID

  init(_ context: GitFocusedRepoContext) {
    workspaceID = context.workspaceID
    workspaceTabID = context.workspaceTabID
    repositoryID = context.repositoryID
  }
}

struct GitSidebarDiffRevision: Hashable {
  let presentation: GitSidebarDiffPresentationIdentity
  var repositoryID: GitRepositoryID { presentation.repositoryID }
  /// Nil for a local target, which is the folder whichever pane shows it.
  let source: PaneContentID?
  let generation: Int

  init(_ context: GitFocusedRepoContext) {
    presentation = GitSidebarDiffPresentationIdentity(context)
    source = context.belongsToSourcePane ? context.sourcePaneContentID : nil
    generation = context.contextGeneration
  }
}

@MainActor @Observable
final class GitSidebarDiffState {
  static let multiFileLimit = DiffPaneFileRailState.focusedFileThreshold

  private(set) var expanded: Set<String> = []
  /// Each path's lane diffs, staged first; a conflicted path holds its conflict diff.
  private(set) var files: [String: [DiffFile]] = [:] { didSet { cachedAvailableStatistics = nil } }
  private(set) var conflicts: [String: GitSidebarConflictPresentation] = [:]
  private var conflictEpochs: [String: UUID] = [:]
  private var conflictEligibility: [String: (epoch: UUID, resolved: Bool)] = [:]
  private(set) var conflictQueue = GitSidebarConflictActionQueue()
  var conflictBusy: Set<String> { conflictQueue.paths }
  private var activeConflictActionID: UUID?
  private(set) var conflictActionFailures: [String: String] = [:]
  private(set) var statistics: [String: DiffStats] = [:] { didSet { cachedAvailableStatistics = nil } }
  private(set) var failures: [String: String] = [:]
  private(set) var statisticsFailed = false
  private var reviewed: [String: String] = [:] { didSet { cachedReviewedPaths = nil } }
  @ObservationIgnored private var cachedAvailableStatistics: [String: DiffStats]?
  @ObservationIgnored private var cachedReviewedPaths: Set<String>?
  private var reviewTask: Task<Void, Never>?
  private(set) var isMarkingAllReviewed = false
  private var context: GitFocusedRepoContext?
  /// The panel showing this. A closing panel can disappear after the next one appeared, so only the
  /// current one ends its reads.
  private var viewer: UUID?
  private var epoch = UUID()
  private var tasks: [String: Task<Void, Never>] = [:]
  private var mostRecentPath: String?
  private var cachePaths: Set<String> = []
  private var statisticsRevision = UUID()
  private var recentPaths: [String] = []
  private struct SyntaxKey: Hashable {
    let path: String
    let lane: DiffLaneIdentity?
  }
  @ObservationIgnored private var syntaxStates: [SyntaxKey: GitSidebarSyntaxState] = [:]
  /// The content change log version each path was last read at. A cancelled or failed read leaves
  /// the old version, so the next reload reads the path again.
  @ObservationIgnored private var readVersions: [String: Int] = [:]

  func reload(context next: GitFocusedRepoContext?, provider: GitSidebarDiffProvider,
    selectedPath: String? = nil, restoredExpansion: Set<String>? = nil, loadStatistics: Bool = true,
    preservePresentationAcrossGenerations: Bool = false, viewer: UUID? = nil) async {
    // Changes are not followed while no panel shows this, so a new one reads everything again.
    let sameOwner = self.viewer == viewer && context?.repositoryID == next?.repositoryID
      && context.map { GitSidebarDiffRevision($0).source } == next.map { GitSidebarDiffRevision($0).source }
      && (preservePresentationAcrossGenerations || context?.contextGeneration == next?.contextGeneration)
    self.viewer = viewer
    let samePresentation = context.map(GitSidebarDiffPresentationIdentity.init)
      == next.map(GitSidebarDiffPresentationIdentity.init)
    #if DEBUG
      if !samePresentation, let next {
        var diagnostic = GitSidebarDiagnostic(.contextReset)
        diagnostic.outcome = .succeeded
        diagnostic.count = files.count
        diagnostic.reason = "debug.git_reset:repository=\(context?.repositoryID != next.repositoryID),pane=\(context?.sourcePaneContentID != next.sourcePaneContentID),generation=\(context?.contextGeneration != next.contextGeneration)"
        provider.diagnose(next, diagnostic)
      }
    #endif
    if !samePresentation { reviewed.removeAll() }
    if !samePresentation { stop() }
    if !sameOwner {
      // Retained previews cannot retain conflict action authority from the previous pane.
      for path in conflicts.keys { files.removeValue(forKey: path) }
      conflicts.removeAll()
      conflictEpochs.removeAll()
      conflictEligibility.removeAll()
      conflictQueue.removeAll()
      activeConflictActionID = nil
      conflictActionFailures.removeAll()
      syntaxStates.values.forEach { $0.cancel() }
      readVersions.removeAll()
    }
    // A refresh supersedes pending reads but keeps completed previews visible.
    epoch = UUID()
    reviewTask?.cancel()
    reviewTask = nil
    isMarkingAllReviewed = false
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    statisticsRevision = UUID()
    let previouslyFailed = statisticsFailed
    statisticsFailed = false
    context = next
    if !samePresentation { expanded = restoredExpansion ?? []; mostRecentPath = nil }
    guard let next else { expanded.removeAll(); return }
    provider.reconcileConflictHistory(next)
    let paths = Set(next.snapshot?.workingTree.changedFiles.filter(Self.includes).map(\.path) ?? [])
    expanded.formIntersection(paths)
    if let selectedPath, paths.contains(selectedPath) {
      expanded.formIntersection([selectedPath])
      if !samePresentation || mostRecentPath != selectedPath {
        expanded = [selectedPath]
      }
      mostRecentPath = selectedPath
    } else if paths.count > Self.multiFileLimit, expanded.count > 1 {
      expanded = mostRecentPath.map { expanded.contains($0) ? [$0] : [] } ?? []
    }
    retainCache(paths)
    dropStaleLaneCaches(next, canReadConflicts: provider.conflictFile != nil)
    reviewed = reviewed.filter { paths.contains($0.key) }
    validateReviewedFiles(provider: provider)
    statistics = statistics.filter { paths.contains($0.key) }
    for path in expanded where !sameOwner || needsRead(path, in: next) { load(path, provider: provider) }
    guard loadStatistics else { return }
    let revision = statisticsRevision
    var diagnostic = GitSidebarDiagnostic(.statistics)
    diagnostic.cacheHit = !statistics.isEmpty
    diagnostic.retainedStaleData = diagnostic.cacheHit
    defer { provider.diagnose(next, diagnostic) }
    do {
      let result = try await provider.statistics(next)
      guard !Task.isCancelled, statisticsRevision == revision else {
        diagnostic.outcome = Task.isCancelled ? .cancelled : .stale
        return
      }
      statistics = result
      diagnostic.outcome = .succeeded
      diagnostic.count = result.count
    } catch {
      guard !Task.isCancelled, statisticsRevision == revision else {
        diagnostic.outcome = Task.isCancelled ? .cancelled : .stale
        return
      }
      if error is CancellationError {
        diagnostic.outcome = .cancelled
        return
      }
      statisticsFailed = true
      diagnostic.outcome = .failed
      diagnostic.needsAttention = !previouslyFailed
    }
  }

  var availableStatistics: [String: DiffStats] {
    // Reading both keeps observation registered even when the cache answers.
    let loaded = files
    var result = statistics
    if let cached = cachedAvailableStatistics { return cached }
    for (path, laneFiles) in loaded where result[path] == nil && laneFiles.allSatisfy({ $0.loadState == nil }) {
      result[path] = laneFiles.map(\.stats).reduce(DiffStats(additions: 0, deletions: 0)) {
        DiffStats(additions: $0.additions + $1.additions, deletions: $0.deletions + $1.deletions)
      }
    }
    cachedAvailableStatistics = result
    return result
  }

  var showsStatisticsFailure: Bool {
    guard statisticsFailed else { return false }
    let available = availableStatistics
    return cachePaths.contains { available[$0] == nil }
  }

  func toggle(_ path: String, fileCount: Int, provider: GitSidebarDiffProvider) {
    guard context != nil else { return }
    if expanded.contains(path) {
      collapse(path)
    } else {
      if fileCount > Self.multiFileLimit {
        for other in expanded { collapse(other) }
      }
      expanded.insert(path)
      mostRecentPath = path
      load(path, provider: provider)
    }
  }

  func select(_ path: String, provider: GitSidebarDiffProvider) {
    guard context != nil else { return }
    for other in expanded where other != path { collapse(other) }
    guard !expanded.contains(path) else { return }
    expanded.insert(path)
    mostRecentPath = path
    load(path, provider: provider)
  }

  static func includes(_ file: GitChangedFile) -> Bool {
    file.isInUncommittedScope
  }

  func toggleAll(paths: [String], provider: GitSidebarDiffProvider) {
    if !expanded.isEmpty {
      for path in expanded { collapse(path) }
    } else {
      // The caller supplies only the selected file above the multi-file threshold.
      for path in paths.prefix(Self.multiFileLimit) { toggle(path, fileCount: paths.count, provider: provider) }
    }
  }


  var reviewedPaths: Set<String> {
    let current = reviewed
    if let cached = cachedReviewedPaths { return cached }
    let paths = Set(current.keys)
    cachedReviewedPaths = paths
    return paths
  }

  func canMarkReviewed(_ path: String) -> Bool {
    guard let laneFiles = files[path] else { return false }
    return Self.canFingerprint(laneFiles)
  }

  func toggleReviewed(_ path: String) {
    if reviewed[path] != nil {
      reviewed[path] = nil
    } else if let laneFiles = files[path], let fingerprint = Self.reviewFingerprint(laneFiles) {
      reviewed[path] = fingerprint
    }
  }

  func toggleAllReviewed(provider: GitSidebarDiffProvider) {
    guard !isMarkingAllReviewed else { return }
    if !reviewedPaths.isEmpty {
      reviewed.removeAll()
    } else {
      markAllReviewed(provider: provider)
    }
  }

  func markAllReviewed(provider: GitSidebarDiffProvider) {
    guard let context, !isMarkingAllReviewed else { return }
    reviewTask?.cancel()
    let paths = cachePaths.sorted()
    let currentEpoch = epoch
    let readVersion = context.contentChanges?.version
    isMarkingAllReviewed = true
    reviewTask = Task { [weak self] in
      defer { if self?.epoch == currentEpoch { self?.isMarkingAllReviewed = false } }
      await Self.readForReview(paths, context: context, provider: provider) { path, laneFiles in
        guard let self, self.epoch == currentEpoch else { return false }
        // Bulk review reads each file but does not populate the preview cache.
        self.reviewed[path] = laneFiles.flatMap(Self.reviewFingerprint)
        if let laneFiles {
          self.readVersions[path] = readVersion
          if self.files[path] != nil { self.files[path] = laneFiles }
        }
        return true
      }
    }
  }

  /// Reads every uncommitted lane of a path, staged first.
  static func laneFiles(
    _ context: GitFocusedRepoContext, path: RepositoryRelativePath, provider: GitSidebarDiffProvider
  ) async throws -> [DiffFile] {
    let lanes = context.snapshot?.workingTree.changedFiles.first { $0.path == path.rawValue }?.uncommittedLanes ?? []
    var files: [DiffFile] = []
    for lane in lanes { files.append(try await provider.file(context, path, lane)) }
    return files
  }

  /// Whether `reviewFingerprint` would produce a value, without hashing the content.
  static func canFingerprint(_ files: [DiffFile]) -> Bool {
    !files.isEmpty && files.allSatisfy(isReviewable)
  }

  static func isReviewable(_ file: DiffFile) -> Bool {
    switch file.fallback {
    case nil: !(file.hunks ?? []).isEmpty
    case .unavailable: false
    case .metadataOnly, .boundedRawPatch: true
    }
  }

  /// Covers every lane of a path; nil when any lane has nothing to fingerprint.
  static func reviewFingerprint(_ files: [DiffFile]) -> String? {
    guard !files.isEmpty else { return nil }
    var parts: [String] = []
    for file in files {
      guard let fingerprint = reviewFingerprint(file) else { return nil }
      parts.append((file.lane?.rawValue ?? "") + ":" + fingerprint)
    }
    return parts.joined(separator: "|")
  }

  /// Identifies the reviewed content so a later change clears the mark. Files without hunks
  /// (binaries, oversized or metadata-only diffs) use their fallback: a Git binary patch carries
  /// both blob IDs, while metadata-only files can only be told apart by status and counts.
  static func reviewFingerprint(_ file: DiffFile) -> String? {
    guard isReviewable(file) else { return nil }
    let hunks = file.hunks ?? []
    var digest = SHA256()
    // Each field is hashed as "<utf8 count>:<bytes>"; feeding the bytes in place avoids per-line copies.
    func append(_ field: String) {
      var prefix = "\(field.utf8.count):"
      prefix.withUTF8 { digest.update(bufferPointer: UnsafeRawBufferPointer($0)) }
      var field = field
      field.withUTF8 { digest.update(bufferPointer: UnsafeRawBufferPointer($0)) }
    }
    append(file.displayPath)
    append(file.oldDisplayPath ?? "")
    append(file.status.rawValue)
    switch file.fallback {
    case .metadataOnly(let reason):
      append(reason)
      append("\(file.stats.additions):\(file.stats.deletions)")
    case .boundedRawPatch(let content, _, let totalBytes, _):
      append(content)
      append(String(totalBytes))
    case .unavailable, nil: break
    }
    for hunk in hunks {
      append(hunk.header)
      for line in hunk.lines {
        append(line.kind.rawValue)
        append(line.oldLineNumber.map(String.init) ?? "")
        append(line.newLineNumber.map(String.init) ?? "")
        append(line.content)
      }
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private func validateReviewedFiles(provider: GitSidebarDiffProvider) {
    guard let context else { return }
    let candidates = reviewed.filter { !expanded.contains($0.key) && isStale($0.key, in: context) }
    let currentEpoch = epoch
    let readVersion = context.contentChanges?.version
    reviewTask = Task { [weak self] in
      await Self.readForReview(candidates.keys.sorted(), context: context, provider: provider) { path, laneFiles in
        guard let self, self.epoch == currentEpoch else { return false }
        guard let laneFiles else { return true }
        self.readVersions[path] = readVersion
        if self.reviewed[path] == candidates[path], Self.reviewFingerprint(laneFiles) != candidates[path] {
          self.reviewed[path] = nil
        }
        // A later re-mark fingerprints the cached preview, so it must match what was just checked.
        if self.files[path] != nil { self.files[path] = laneFiles }
        return true
      }
    }
  }

  /// Reads up to four files at once and applies each as it arrives, until `apply` returns false or
  /// the task is cancelled.
  private static func readForReview(
    _ paths: [String], context: GitFocusedRepoContext, provider: GitSidebarDiffProvider,
    apply: (String, [DiffFile]?) -> Bool
  ) async {
    await withTaskGroup(of: (String, [DiffFile]?).self) { group in
      var waiting = paths.compactMap { RepositoryRelativePath(rawValue: $0) }[...]
      func readNext() {
        guard let path = waiting.popFirst() else { return }
        _ = group.addTaskUnlessCancelled {
          (path.rawValue, try? await laneFiles(context, path: path, provider: provider))
        }
      }
      for _ in 0..<4 { readNext() }
      while let (path, laneFiles) = await group.next() {
        guard !Task.isCancelled, apply(path, laneFiles) else { return group.cancelAll() }
        readNext()
      }
    }
  }

  func syntaxState(for path: String, lane: DiffLaneIdentity? = nil) -> GitSidebarSyntaxState {
    let key = SyntaxKey(path: path, lane: lane)
    if let state = syntaxStates[key] { return state }
    let state = GitSidebarSyntaxState()
    syntaxStates[key] = state
    return state
  }

  // Tab switches cancel work but keep bounded, completed previews for revalidation on return.
  func suspend() {
    epoch = UUID()
    reviewTask?.cancel()
    reviewTask = nil
    isMarkingAllReviewed = false
    statisticsRevision = UUID()
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    syntaxStates.values.forEach { $0.cancel() }
  }

  /// The panel stopped showing this. Everything it read stays.
  func leave(_ viewer: UUID) {
    guard self.viewer == viewer else { return }
    self.viewer = nil
    suspend()
  }

  func stop() {
    suspend()
    cachePaths.removeAll()
    recentPaths.removeAll()
    files.removeAll()
    conflicts.removeAll()
    conflictEpochs.removeAll()
    conflictEligibility.removeAll()
    conflictQueue.removeAll()
    activeConflictActionID = nil
    conflictActionFailures.removeAll()
    syntaxStates.values.forEach { $0.stop() }
    syntaxStates.removeAll()
    statistics.removeAll()
    failures.removeAll()
    statisticsFailed = false
  }

  func allConflictsResolved(in current: GitFocusedRepoContext) -> Bool {
    guard let context, GitSidebarDiffRevision(context) == GitSidebarDiffRevision(current),
      let tree = current.snapshot?.workingTree else { return false }
    return tree.changedFiles.filter { $0.conflict != nil || $0.status == .conflicted }.allSatisfy {
      guard tasks[$0.path] == nil, !conflictBusy.contains($0.path) else { return false }
      if conflictEpochs[$0.path] == epoch { return conflicts[$0.path]?.canStage == true }
      return conflictEligibility[$0.path]?.epoch == epoch && conflictEligibility[$0.path]?.resolved == true
    }
  }

  // Prepare displayed data sequentially; eligibility reads do not expand the diff cache.
  func prepare(paths: [String], provider: GitSidebarDiffProvider, revalidate: Bool = false) async {
    let currentEpoch = epoch
    let canLoadDisplayed = cachePaths.count <= Self.multiFileLimit || (revalidate && paths.count == 1)
    for path in paths {
      guard !Task.isCancelled, epoch == currentEpoch else { return }
      if canLoadDisplayed && (revalidate || (conflicts[path] != nil && conflictEpochs[path] != epoch)
        || (files[path] == nil && failures[path] == nil)) {
        load(path, provider: provider)
      }
      await tasks[path]?.value
    }
    await prepareConflictEligibility(provider: provider, epoch: currentEpoch)
  }

  private func prepareConflictEligibility(provider: GitSidebarDiffProvider, epoch currentEpoch: UUID) async {
    guard let context, let read = provider.conflictFile else { return }
    let paths = context.snapshot?.workingTree.changedFiles.filter {
      $0.conflict != nil || $0.status == .conflicted
    }.map(\.path) ?? []
    for path in paths {
      guard !Task.isCancelled, epoch == currentEpoch else { return }
      guard conflictEpochs[path] != currentEpoch, conflictEligibility[path]?.epoch != currentEpoch,
        !conflictBusy.contains(path) else { continue }
      do {
        let presentation = try await read(context, path)
        guard !Task.isCancelled, epoch == currentEpoch else { return }
        conflictEligibility[path] = (currentEpoch, presentation.canStage)
      } catch {
        guard !Task.isCancelled, epoch == currentEpoch else { return }
        conflictEligibility[path] = (currentEpoch, false)
      }
    }
  }

  private func retainCache(_ paths: Set<String>) {
    cachePaths = paths
    files = files.filter { paths.contains($0.key) }
    conflicts = conflicts.filter { paths.contains($0.key) }
    conflictActionFailures = conflictActionFailures.filter { paths.contains($0.key) }
    recentPaths.removeAll { !paths.contains($0) }
    for key in syntaxStates.keys where !paths.contains(key.path) {
      syntaxStates.removeValue(forKey: key)?.stop()
    }
    failures = failures.filter { paths.contains($0.key) }
    for path in tasks.keys where !paths.contains(path) {
      tasks.removeValue(forKey: path)?.cancel()
    }
  }

  /// A cached preview whose lanes or conflict state no longer match the status must be read again,
  /// e.g. after a collapsed file is staged, unstaged or becomes conflicted.
  private func dropStaleLaneCaches(_ context: GitFocusedRepoContext, canReadConflicts: Bool) {
    let rows = Dictionary(
      (context.snapshot?.workingTree.changedFiles ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    for (path, cached) in files {
      guard let row = rows[path] else { continue }
      let isConflicted = row.status == .conflicted || row.conflict != nil
      let stale: Bool
      var keepsPreview = false
      if conflicts[path] != nil {
        stale = !isConflicted
      } else if isConflicted && canReadConflicts {
        stale = true
      } else {
        let lanes = row.uncommittedLanes
        stale = cached.count != lanes.count || zip(cached, lanes).contains { $0.lane != nil && $0.lane != $1 }
        // An expanded row keeps its old lanes on screen until the new read replaces them.
        keepsPreview = expanded.contains(path)
      }
      guard stale, !keepsPreview else { continue }
      files.removeValue(forKey: path)
      recentPaths.removeAll { $0 == path }
      conflicts.removeValue(forKey: path)
      conflictEpochs.removeValue(forKey: path)
      for key in syntaxStates.keys where key.path == path { syntaxStates.removeValue(forKey: key)?.stop() }
    }
  }

  private func touchCachedFile(_ path: String, provider: GitSidebarDiffProvider) {
    guard files[path] != nil else { return }
    recentPaths.removeAll { $0 == path }
    recentPaths.append(path)
    while files.count > Self.multiFileLimit, let oldest = recentPaths.first(where: { !expanded.contains($0) }) {
      recentPaths.removeAll { $0 == oldest }
      if let context {
        var diagnostic = GitSidebarDiagnostic(.cacheEviction, path: oldest)
        diagnostic.outcome = .succeeded
        diagnostic.count = files.count - 1
        provider.diagnose(context, diagnostic)
      }
      files.removeValue(forKey: oldest)
      if let conflict = conflicts.removeValue(forKey: oldest), let readEpoch = conflictEpochs.removeValue(forKey: oldest) {
        conflictEligibility[oldest] = (readEpoch, conflict.canStage)
      }
      for key in syntaxStates.keys where key.path == oldest { syntaxStates.removeValue(forKey: key)?.stop() }
      failures.removeValue(forKey: oldest)
    }
  }

  private func collapse(_ path: String) {
    expanded.remove(path)
    tasks.removeValue(forKey: path)?.cancel()
    failures.removeValue(forKey: path)
  }

  /// Whether a watcher named this path (or could have) since it was last read.
  private func isStale(_ path: String, in next: GitFocusedRepoContext) -> Bool {
    guard let log = next.contentChanges, let read = readVersions[path] else { return true }
    return read < log.lastChange(of: path)
  }

  private func needsRead(_ path: String, in next: GitFocusedRepoContext) -> Bool {
    files[path] == nil || failures[path] != nil || conflicts[path] != nil || isStale(path, in: next)
  }

  private func load(_ path: String, provider: GitSidebarDiffProvider) {
    guard tasks[path] == nil, !conflictBusy.contains(path), cachePaths.contains(path),
      let context, let relativePath = RepositoryRelativePath(rawValue: path) else { return }
    touchCachedFile(path, provider: provider)
    let currentEpoch = epoch
    let readVersion = context.contentChanges?.version
    let hadFailure = failures[path] != nil
    var diagnostic = GitSidebarDiagnostic(.load, path: path)
    diagnostic.cacheHit = files[path] != nil
    diagnostic.retainedStaleData = diagnostic.cacheHit
    tasks[path] = Task { [weak self] in
      defer { provider.diagnose(context, diagnostic) }
      do {
        let conflict: GitSidebarConflictPresentation?
        let laneFiles: [DiffFile]
        if let conflictFile = provider.conflictFile,
          context.snapshot?.workingTree.changedFiles.contains(where: {
            $0.path == path && ($0.conflict != nil || $0.status == .conflicted)
          }) == true {
          let presentation = try await conflictFile(context, path)
          conflict = presentation
          laneFiles = [presentation.snapshot.diff]
        } else {
          conflict = nil
          laneFiles = try await Self.laneFiles(context, path: relativePath, provider: provider)
        }
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.cachePaths.contains(path) else {
          diagnostic.outcome = Task.isCancelled ? .cancelled : .stale
          return
        }
        if let reviewed = self.reviewed[path], reviewed != Self.reviewFingerprint(laneFiles) {
          self.reviewed[path] = nil
        }
        diagnostic.outcome = laneFiles.allSatisfy { $0.fallback == nil } ? .succeeded : .fallback
        diagnostic.count = laneFiles.reduce(0) { $0 + ($1.hunks?.reduce(0) { $0 + $1.lines.count } ?? 0) }
        self.files[path] = laneFiles
        self.readVersions[path] = readVersion
        self.conflicts[path] = conflict
        self.conflictEpochs[path] = conflict == nil ? nil : currentEpoch
        self.touchCachedFile(path, provider: provider)
        self.failures[path] = nil
        self.tasks[path] = nil
      } catch {
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.cachePaths.contains(path) else {
          diagnostic.outcome = Task.isCancelled ? .cancelled : .stale
          return
        }
        diagnostic.outcome = error is CancellationError ? .cancelled : .failed
        diagnostic.needsAttention = !(error is CancellationError) && !hadFailure
        if context.snapshot?.workingTree.changedFiles.contains(where: {
          $0.path == path && ($0.conflict != nil || $0.status == .conflicted)
        }) == true {
          self.files[path] = nil
          self.conflicts[path] = nil
          self.failures[path] = error.localizedDescription
        } else {
          self.failures[path] = "Could not load this diff. Collapse and reopen to retry."
        }
        self.tasks[path] = nil
      }
    }
  }

  func performConflict(_ action: GitSidebarConflictAction, path: String, provider: GitSidebarDiffProvider) {
    guard context != nil, let presentation = conflicts[path], !presentation.isBlocked,
      provider.conflictAction != nil,
      conflictQueue.enqueue(snapshot: presentation.snapshot, action: action) else { return }
    tasks.removeValue(forKey: path)?.cancel()
    conflictActionFailures[path] = nil
    runNextConflict(provider: provider)
  }

  private func runNextConflict(provider: GitSidebarDiffProvider) {
    guard activeConflictActionID == nil, let entry = conflictQueue.entries.first,
      let context, let perform = provider.conflictAction else { return }
    let owner = GitSidebarDiffRevision(context)
    activeConflictActionID = entry.id
    Task { [weak self] in
      do {
        let result = try await perform(context, entry.snapshot, entry.action)
        guard let self, self.activeConflictActionID == entry.id else { return }
        guard let current = self.context, current.repositoryID == owner.repositoryID,
          GitSidebarDiffRevision(current).source == owner.source, current.contextGeneration == owner.generation
        else { return }
        try self.conflictQueue.completeFirst(result: result)
        self.conflicts[entry.path] = result
        self.conflictEpochs[entry.path] = result == nil ? nil : self.epoch
        self.tasks.removeValue(forKey: entry.path)?.cancel()
        // Staging leaves the preview visible until refreshed status removes the row.
        if let result { self.files[entry.path] = [result.snapshot.diff] }
        self.activeConflictActionID = nil
        self.runNextConflict(provider: provider)
      } catch {
        guard let self, self.activeConflictActionID == entry.id else { return }
        self.activeConflictActionID = nil
        self.conflictQueue.remove(path: entry.path)
        guard let current = self.context, current.repositoryID == owner.repositoryID,
          GitSidebarDiffRevision(current).source == owner.source, current.contextGeneration == owner.generation
        else { return }
        self.conflictActionFailures[entry.path] = error.localizedDescription
        self.tasks.removeValue(forKey: entry.path)?.cancel()
        self.load(entry.path, provider: provider)
        self.runNextConflict(provider: provider)
      }
    }
  }
}

/// A read-only scope's document and, for a branch, what the read resolved.
public struct GitSidebarCapturedRead: Sendable {
  public let document: DiffDocument
  public let branch: GitBranchDiffResolution?

  public init(document: DiffDocument, branch: GitBranchDiffResolution? = nil) {
    self.document = document
    self.branch = branch
  }
}
