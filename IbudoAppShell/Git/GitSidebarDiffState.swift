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
  public var diagnose: @MainActor @Sendable (GitFocusedRepoContext, GitSidebarDiagnostic) -> Void = { _, _ in }
  public var statistics: @MainActor @Sendable (GitFocusedRepoContext, DiffLaneIdentity) async throws -> [String: DiffStats]
  public var file: @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile

  /// Bytes of the lane's version of a changed file, used to preview binary images.
  public var imageData: (@MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> Data)?

  public var contextFile: (@MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity, Int) async throws -> DiffFile)?

  public var syntaxHighlight: (@Sendable (String, String) async throws -> [NativeSyntaxToken])?

  public var commentSession: @MainActor @Sendable (GitFocusedRepoContext, DiffFile, Int) -> GitSidebarCommentSession? = { _, _, _ in nil }

  public var applyHunk: (@MainActor @Sendable (GitFocusedRepoContext, DiffFile, DiffHunk, DiffLine?) -> String?)?

  public var revert: (@MainActor @Sendable (GitFocusedRepoContext, [GitChangedFile]) -> String?)?

  public var conflictFile: (@MainActor @Sendable (GitFocusedRepoContext, String) async throws -> GitSidebarConflictPresentation)?
  public var conflictAction: (@MainActor @Sendable (GitFocusedRepoContext, GitConflictFileSnapshot, GitSidebarConflictAction) async throws -> GitSidebarConflictPresentation?)?
  public var reconcileConflictHistory: @MainActor @Sendable (GitFocusedRepoContext) -> Void = { _ in }

  public var performFileAction: @MainActor @Sendable (GitFocusedRepoContext, String, GitSidebarFileAction) -> String?

  public init(
    statistics: @escaping @MainActor @Sendable (GitFocusedRepoContext, DiffLaneIdentity) async throws -> [String: DiffStats],
    file: @escaping @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile,
    performFileAction: @escaping @MainActor @Sendable (GitFocusedRepoContext, String, GitSidebarFileAction) -> String? = { _, _, _ in "File actions are unavailable." }
  ) {
    self.statistics = statistics
    self.file = file
    self.performFileAction = performFileAction
  }

  public static let unavailable = Self(
    statistics: { _, _ in throw CancellationError() }, file: { _, _, _ in throw CancellationError() })
}

// Loaded pixels belong to a directory; pane generations still own requests and actions.
struct GitSidebarDiffPresentationIdentity: Hashable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let repositoryID: GitRepositoryID
  let cwd: String

  init(_ context: GitFocusedRepoContext) {
    workspaceID = context.workspaceID
    workspaceTabID = context.workspaceTabID
    repositoryID = context.repositoryID
    cwd = context.localCWD
  }
}

struct GitSidebarDiffRevision: Hashable {
  let presentation: GitSidebarDiffPresentationIdentity
  var repositoryID: GitRepositoryID { presentation.repositoryID }
  let source: PaneContentID
  let generation: Int
  let updatedAt: Date

  init(_ context: GitFocusedRepoContext) {
    presentation = GitSidebarDiffPresentationIdentity(context)
    source = context.sourcePaneContentID
    generation = context.contextGeneration
    updatedAt = context.snapshot?.cacheFreshness?.updatedAt ?? context.resolvedAt
  }
}

@MainActor @Observable
final class GitSidebarDiffState {
  static let multiFileLimit = ChangesPaneFileRailState.focusedFileThreshold

  private(set) var expanded: Set<String> = []
  private(set) var files: [String: DiffFile] = [:]
  private(set) var conflicts: [String: GitSidebarConflictPresentation] = [:]
  private var conflictEpochs: [String: UUID] = [:]
  private var conflictEligibility: [String: (epoch: UUID, resolved: Bool)] = [:]
  private(set) var conflictQueue = GitSidebarConflictActionQueue()
  var conflictBusy: Set<String> { conflictQueue.paths }
  private var activeConflictActionID: UUID?
  private(set) var conflictActionFailures: [String: String] = [:]
  private(set) var statistics: [String: DiffStats] = [:]
  private(set) var failures: [String: String] = [:]
  private(set) var statisticsFailed = false
  private(set) var mode: DiffLaneIdentity = .unstaged
  private var reviewed: [DiffLaneIdentity: [String: String]] = [:]
  private var reviewTask: Task<Void, Never>?
  private(set) var isMarkingAllReviewed = false
  private var context: GitFocusedRepoContext?
  private var epoch = UUID()
  private var tasks: [String: Task<Void, Never>] = [:]
  private var mostRecentPath: String?
  private var cachePaths: Set<String> = []
  private var statisticsRevision = UUID()
  private var recentPaths: [String] = []
  @ObservationIgnored private var syntaxStates: [String: GitSidebarSyntaxState] = [:]

  func reload(context next: GitFocusedRepoContext?, provider: GitSidebarDiffProvider,
    selectedPath: String? = nil, mode: DiffLaneIdentity = .unstaged, loadStatistics: Bool = true,
    preservePresentationAcrossGenerations: Bool = false) async {
    let sameOwner = context?.repositoryID == next?.repositoryID
      && context?.sourcePaneContentID == next?.sourcePaneContentID
      && (preservePresentationAcrossGenerations || context?.contextGeneration == next?.contextGeneration)
    let samePresentation = context.map(GitSidebarDiffPresentationIdentity.init)
      == next.map(GitSidebarDiffPresentationIdentity.init)
    let sameMode = self.mode == mode
    #if DEBUG
      if (!samePresentation || !sameMode), let next {
        var diagnostic = GitSidebarDiagnostic(.contextReset, mode: mode)
        diagnostic.outcome = .succeeded
        diagnostic.count = files.count
        diagnostic.reason = "debug.git_reset:repository=\(context?.repositoryID != next.repositoryID),pane=\(context?.sourcePaneContentID != next.sourcePaneContentID),generation=\(context?.contextGeneration != next.contextGeneration),mode=\(!sameMode)"
        provider.diagnose(next, diagnostic)
      }
    #endif
    self.mode = mode
    if !samePresentation { reviewed.removeAll() }
    if !samePresentation || !sameMode { stop() }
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
    if !samePresentation || !sameMode { expanded.removeAll(); mostRecentPath = nil }
    guard let next else { expanded.removeAll(); return }
    provider.reconcileConflictHistory(next)
    let paths = Set(next.snapshot?.workingTree.changedFiles.filter { Self.includes($0, mode: mode) }.map(\.path) ?? [])
    expanded.formIntersection(paths)
    if let selectedPath, paths.contains(selectedPath) {
      expanded.formIntersection([selectedPath])
      if !samePresentation || !sameMode || mostRecentPath != selectedPath {
        expanded = [selectedPath]
      }
      mostRecentPath = selectedPath
    } else if paths.count > Self.multiFileLimit, expanded.count > 1 {
      expanded = mostRecentPath.map { expanded.contains($0) ? [$0] : [] } ?? []
    }
    retainCache(paths)
    for lane in reviewed.keys {
      let remaining = Set(next.snapshot?.workingTree.changedFiles.filter { Self.includes($0, mode: lane) }.map(\.path) ?? [])
      reviewed[lane] = reviewed[lane]?.filter { remaining.contains($0.key) }
    }
    validateReviewedFiles(provider: provider)
    statistics = statistics.filter { paths.contains($0.key) }
    for path in expanded { load(path, provider: provider) }
    guard loadStatistics else { return }
    let revision = statisticsRevision
    var diagnostic = GitSidebarDiagnostic(.statistics, mode: mode)
    diagnostic.cacheHit = !statistics.isEmpty
    diagnostic.retainedStaleData = diagnostic.cacheHit
    defer { provider.diagnose(next, diagnostic) }
    do {
      let result = try await provider.statistics(next, mode)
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
    var result = statistics
    for (path, file) in files where result[path] == nil && file.loadState == nil {
      result[path] = file.stats
    }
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

  static func includes(_ file: GitChangedFile, mode: DiffLaneIdentity) -> Bool {
    guard !GitPanelModel.isIgnored(file) else { return false }
    return (mode == .staged ? file.stagedState : file.unstagedState) != .none || file.conflict != nil
  }

  func toggleAll(paths: [String], provider: GitSidebarDiffProvider) {
    if !expanded.isEmpty {
      for path in expanded { collapse(path) }
    } else {
      // The caller supplies only the selected file above the multi-file threshold.
      for path in paths.prefix(Self.multiFileLimit) { toggle(path, fileCount: paths.count, provider: provider) }
    }
  }

  var reviewedPaths: Set<String> { Set(reviewed[mode, default: [:]].keys) }

  func canMarkReviewed(_ path: String) -> Bool {
    guard let file = files[path] else { return false }
    return Self.reviewFingerprint(file) != nil
  }

  func toggleReviewed(_ path: String) {
    if reviewed[mode]?[path] != nil {
      reviewed[mode]?[path] = nil
    } else if canMarkReviewed(path), let file = files[path], let fingerprint = Self.reviewFingerprint(file) {
      reviewed[mode, default: [:]][path] = fingerprint
    }
  }

  func toggleAllReviewed(provider: GitSidebarDiffProvider) {
    guard !isMarkingAllReviewed else { return }
    if !reviewedPaths.isEmpty {
      reviewed[mode] = nil
    } else {
      markAllReviewed(provider: provider)
    }
  }

  func markAllReviewed(provider: GitSidebarDiffProvider) {
    guard let context, !isMarkingAllReviewed else { return }
    reviewTask?.cancel()
    let paths = cachePaths.sorted()
    let currentEpoch = epoch
    let lane = mode
    isMarkingAllReviewed = true
    reviewTask = Task { [weak self] in
      defer { if self?.epoch == currentEpoch { self?.isMarkingAllReviewed = false } }
      for path in paths {
        guard !Task.isCancelled, self?.epoch == currentEpoch,
          let relativePath = RepositoryRelativePath(rawValue: path) else { return }
        let file = try? await provider.file(context, relativePath, lane)
        guard let self, !Task.isCancelled, self.epoch == currentEpoch else { return }
        // Bulk review reads each file but does not populate the preview cache.
        self.reviewed[lane, default: [:]][path] = file.flatMap(Self.reviewFingerprint)
        if let file, self.files[path] != nil { self.files[path] = file }
      }
    }
  }

  /// Identifies the reviewed content so a later change clears the mark. Files without hunks
  /// (binaries, oversized or metadata-only diffs) use their fallback: a Git binary patch carries
  /// both blob IDs, while metadata-only files can only be told apart by status and counts.
  static func reviewFingerprint(_ file: DiffFile) -> String? {
    let hunks = file.hunks ?? []
    switch file.fallback {
    case nil: guard !hunks.isEmpty else { return nil }
    case .unavailable: return nil
    case .metadataOnly, .boundedRawPatch: break
    }
    var digest = SHA256()
    func append(_ field: String) {
      digest.update(data: Data("\(field.utf8.count):".utf8))
      digest.update(data: Data(field.utf8))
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
    let candidates = reviewed[mode, default: [:]].filter { !expanded.contains($0.key) }
    let currentEpoch = epoch
    let lane = mode
    reviewTask = Task { [weak self] in
      for (path, fingerprint) in candidates.sorted(by: { $0.key < $1.key }) {
        guard !Task.isCancelled, self?.epoch == currentEpoch,
          let relativePath = RepositoryRelativePath(rawValue: path) else { return }
        let file = try? await provider.file(context, relativePath, lane)
        guard let self, !Task.isCancelled, self.epoch == currentEpoch else { return }
        guard let file else { continue }
        if self.reviewed[lane]?[path] == fingerprint, Self.reviewFingerprint(file) != fingerprint {
          self.reviewed[lane]?[path] = nil
        }
        // A later re-mark fingerprints the cached preview, so it must match what was just checked.
        if lane == self.mode, self.files[path] != nil { self.files[path] = file }
      }
    }
  }

  func syntaxState(for path: String) -> GitSidebarSyntaxState {
    if let state = syntaxStates[path] { return state }
    let state = GitSidebarSyntaxState()
    syntaxStates[path] = state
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
    guard mode == .unstaged, let context, let read = provider.conflictFile else { return }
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
    for path in syntaxStates.keys where !paths.contains(path) {
      syntaxStates.removeValue(forKey: path)?.stop()
    }
    failures = failures.filter { paths.contains($0.key) }
    for path in tasks.keys where !paths.contains(path) {
      tasks.removeValue(forKey: path)?.cancel()
    }
  }

  private func touchCachedFile(_ path: String, provider: GitSidebarDiffProvider) {
    guard files[path] != nil else { return }
    recentPaths.removeAll { $0 == path }
    recentPaths.append(path)
    while files.count > Self.multiFileLimit, let oldest = recentPaths.first(where: { !expanded.contains($0) }) {
      recentPaths.removeAll { $0 == oldest }
      if let context {
        var diagnostic = GitSidebarDiagnostic(.cacheEviction, mode: mode, path: oldest)
        diagnostic.outcome = .succeeded
        diagnostic.count = files.count - 1
        provider.diagnose(context, diagnostic)
      }
      files.removeValue(forKey: oldest)
      if let conflict = conflicts.removeValue(forKey: oldest), let readEpoch = conflictEpochs.removeValue(forKey: oldest) {
        conflictEligibility[oldest] = (readEpoch, conflict.canStage)
      }
      syntaxStates.removeValue(forKey: oldest)?.stop()
      failures.removeValue(forKey: oldest)
    }
  }

  private func collapse(_ path: String) {
    expanded.remove(path)
    tasks.removeValue(forKey: path)?.cancel()
    failures.removeValue(forKey: path)
  }

  private func load(_ path: String, provider: GitSidebarDiffProvider) {
    guard tasks[path] == nil, !conflictBusy.contains(path), cachePaths.contains(path),
      let context, let relativePath = RepositoryRelativePath(rawValue: path) else { return }
    touchCachedFile(path, provider: provider)
    let currentEpoch = epoch
    let mode = mode
    let hadFailure = failures[path] != nil
    var diagnostic = GitSidebarDiagnostic(.load, mode: mode, path: path)
    diagnostic.cacheHit = files[path] != nil
    diagnostic.retainedStaleData = diagnostic.cacheHit
    tasks[path] = Task { [weak self] in
      defer { provider.diagnose(context, diagnostic) }
      do {
        let conflict: GitSidebarConflictPresentation?
        let file: DiffFile
        if let conflictFile = provider.conflictFile,
          context.snapshot?.workingTree.changedFiles.contains(where: {
            $0.path == path && ($0.conflict != nil || $0.status == .conflicted)
          }) == true {
          let presentation = try await conflictFile(context, path)
          conflict = presentation
          file = presentation.snapshot.diff
        } else {
          conflict = nil
          file = try await provider.file(context, relativePath, mode)
        }
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.cachePaths.contains(path) else {
          diagnostic.outcome = Task.isCancelled ? .cancelled : .stale
          return
        }
        if let reviewed = self.reviewed[mode]?[path], reviewed != Self.reviewFingerprint(file) {
          self.reviewed[mode]?[path] = nil
        }
        diagnostic.outcome = file.fallback == nil ? .succeeded : .fallback
        diagnostic.count = file.hunks?.reduce(0) { $0 + $1.lines.count }
        self.files[path] = file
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
    let actionMode = mode
    activeConflictActionID = entry.id
    Task { [weak self] in
      do {
        let result = try await perform(context, entry.snapshot, entry.action)
        guard let self, self.activeConflictActionID == entry.id else { return }
        guard let current = self.context, current.repositoryID == owner.repositoryID,
          current.sourcePaneContentID == owner.source, current.contextGeneration == owner.generation,
          self.mode == actionMode else { return }
        try self.conflictQueue.completeFirst(result: result)
        self.conflicts[entry.path] = result
        self.conflictEpochs[entry.path] = result == nil ? nil : self.epoch
        self.tasks.removeValue(forKey: entry.path)?.cancel()
        // Staging leaves the preview visible until refreshed status removes the row.
        if let result { self.files[entry.path] = result.snapshot.diff }
        self.activeConflictActionID = nil
        self.runNextConflict(provider: provider)
      } catch {
        guard let self, self.activeConflictActionID == entry.id else { return }
        self.activeConflictActionID = nil
        self.conflictQueue.remove(path: entry.path)
        guard let current = self.context, current.repositoryID == owner.repositoryID,
          current.sourcePaneContentID == owner.source, current.contextGeneration == owner.generation,
          self.mode == actionMode else { return }
        self.conflictActionFailures[entry.path] = error.localizedDescription
        self.tasks.removeValue(forKey: entry.path)?.cancel()
        self.load(entry.path, provider: provider)
        self.runNextConflict(provider: provider)
      }
    }
  }
}
