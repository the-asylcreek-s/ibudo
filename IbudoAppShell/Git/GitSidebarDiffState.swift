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

  public var requiresLocalFile: Bool { self == .revealInFinder || self == .openExternally }
}

public struct GitSidebarDiffProvider: Sendable {
  public var statistics: @MainActor @Sendable (GitFocusedRepoContext, DiffLaneIdentity) async throws -> [String: DiffStats]
  public var file: @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile

  public var contextFile: (@MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity, Int) async throws -> DiffFile)?

  public var syntaxHighlight: (@Sendable (String, String) async throws -> [NativeSyntaxToken])?

  public var commentSession: @MainActor @Sendable (GitFocusedRepoContext, DiffFile, Int) -> GitSidebarCommentSession? = { _, _, _ in nil }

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

struct GitSidebarDiffRevision: Hashable {
  let repositoryID: GitRepositoryID
  let source: PaneContentID
  let generation: Int
  let updatedAt: Date

  init(_ context: GitFocusedRepoContext) {
    repositoryID = context.repositoryID
    source = context.sourcePaneContentID
    generation = context.contextGeneration
    updatedAt = context.snapshot?.cacheFreshness?.updatedAt ?? context.resolvedAt
  }
}

@MainActor @Observable
final class GitSidebarDiffState {
  private(set) var expanded: Set<String> = []
  private(set) var files: [String: DiffFile] = [:]
  private(set) var statistics: [String: DiffStats] = [:]
  private(set) var failures: [String: String] = [:]
  private(set) var statisticsFailed = false
  private(set) var mode: DiffLaneIdentity = .unstaged
  private var context: GitFocusedRepoContext?
  private var epoch = UUID()
  private var tasks: [String: Task<Void, Never>] = [:]
  private var mostRecentPath: String?
  private var cachePaths: Set<String> = []
  private var statisticsRevision = UUID()
  private var recentPaths: [String] = []
  private let cacheLimit = 20
  @ObservationIgnored private var syntaxStates: [String: GitSidebarSyntaxState] = [:]

  func reload(context next: GitFocusedRepoContext?, provider: GitSidebarDiffProvider,
    selectedPath: String? = nil, mode: DiffLaneIdentity = .unstaged) async {
    let sameOwner = context?.repositoryID == next?.repositoryID
      && context?.sourcePaneContentID == next?.sourcePaneContentID
      && context?.contextGeneration == next?.contextGeneration
    let sameMode = self.mode == mode
    self.mode = mode
    if !sameOwner || !sameMode { stop() }
    // A refresh supersedes pending reads but keeps completed previews visible.
    epoch = UUID()
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    statisticsRevision = UUID()
    statisticsFailed = false
    context = next
    if !sameOwner || !sameMode { expanded.removeAll(); mostRecentPath = nil }
    guard let next else { expanded.removeAll(); return }
    let paths = Set(next.snapshot?.workingTree.changedFiles.filter { Self.includes($0, mode: mode) }.map(\.path) ?? [])
    expanded.formIntersection(paths)
    if let selectedPath, paths.contains(selectedPath) {
      expanded.formIntersection([selectedPath])
      if !sameOwner || !sameMode || mostRecentPath != selectedPath {
        expanded = [selectedPath]
      }
      mostRecentPath = selectedPath
    } else if paths.count > 20, expanded.count > 1 {
      expanded = mostRecentPath.map { expanded.contains($0) ? [$0] : [] } ?? []
    }
    retainCache(paths)
    statistics = statistics.filter { paths.contains($0.key) }
    for path in expanded { load(path, provider: provider) }
    let revision = statisticsRevision
    do {
      let result = try await provider.statistics(next, mode)
      guard !Task.isCancelled, statisticsRevision == revision else { return }
      statistics = result
    } catch {
      guard !Task.isCancelled, statisticsRevision == revision else { return }
      statisticsFailed = true
    }
  }

  func toggle(_ path: String, fileCount: Int, provider: GitSidebarDiffProvider) {
    guard context != nil else { return }
    if expanded.contains(path) {
      collapse(path)
    } else {
      if fileCount > 20 {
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
      // The caller supplies only the selected file above the twenty-file threshold.
      for path in paths.prefix(20) { toggle(path, fileCount: paths.count, provider: provider) }
    }
  }

  func syntaxState(for path: String) -> GitSidebarSyntaxState {
    if let state = syntaxStates[path] { return state }
    let state = GitSidebarSyntaxState()
    syntaxStates[path] = state
    return state
  }

  func stop() {
    epoch = UUID()
    statisticsRevision = UUID()
    cachePaths.removeAll()
    recentPaths.removeAll()
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    files.removeAll()
    syntaxStates.values.forEach { $0.stop() }
    syntaxStates.removeAll()
    statistics.removeAll()
    failures.removeAll()
    statisticsFailed = false
  }

  // Prepare data only, sequentially; text views are still created only on expansion.
  func prepare(paths: [String], provider: GitSidebarDiffProvider) async {
    guard cachePaths.count <= cacheLimit else { return }
    let currentEpoch = epoch
    for path in paths where files[path] == nil && failures[path] == nil {
      guard !Task.isCancelled, epoch == currentEpoch else { return }
      load(path, provider: provider)
      await tasks[path]?.value
    }
  }

  private func retainCache(_ paths: Set<String>) {
    cachePaths = paths
    files = files.filter { paths.contains($0.key) }
    recentPaths.removeAll { !paths.contains($0) }
    for path in syntaxStates.keys where !paths.contains(path) {
      syntaxStates.removeValue(forKey: path)?.stop()
    }
    failures = failures.filter { paths.contains($0.key) }
    for path in tasks.keys where !paths.contains(path) {
      tasks.removeValue(forKey: path)?.cancel()
    }
  }

  private func touchCachedFile(_ path: String) {
    guard files[path] != nil else { return }
    recentPaths.removeAll { $0 == path }
    recentPaths.append(path)
    while files.count > cacheLimit, let oldest = recentPaths.first(where: { !expanded.contains($0) }) {
      recentPaths.removeAll { $0 == oldest }
      files.removeValue(forKey: oldest)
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
    guard tasks[path] == nil, cachePaths.contains(path),
      let context, let relativePath = RepositoryRelativePath(rawValue: path) else { return }
    touchCachedFile(path)
    let currentEpoch = epoch
    let mode = mode
    tasks[path] = Task { [weak self] in
      do {
        let file = try await provider.file(context, relativePath, mode)
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.cachePaths.contains(path) else { return }
        self.files[path] = file
        self.touchCachedFile(path)
        self.failures[path] = nil
        self.tasks[path] = nil
      } catch {
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.cachePaths.contains(path) else { return }
        self.failures[path] = "Could not load this diff. Collapse and reopen to retry."
        self.tasks[path] = nil
      }
    }
  }
}
