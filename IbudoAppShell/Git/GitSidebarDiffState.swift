import Foundation
import IbudoCore
import Observation

public struct GitSidebarDiffProvider: Sendable {
  public var statistics: @MainActor @Sendable (GitFocusedRepoContext, DiffLaneIdentity) async throws -> [String: DiffStats]
  public var file: @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile

  public init(
    statistics: @escaping @MainActor @Sendable (GitFocusedRepoContext, DiffLaneIdentity) async throws -> [String: DiffStats],
    file: @escaping @MainActor @Sendable (GitFocusedRepoContext, RepositoryRelativePath, DiffLaneIdentity) async throws -> DiffFile
  ) {
    self.statistics = statistics
    self.file = file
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

  func reload(context next: GitFocusedRepoContext?, provider: GitSidebarDiffProvider,
    selectedPath: String? = nil, mode: DiffLaneIdentity = .unstaged) async {
    let sameOwner = context?.repositoryID == next?.repositoryID
      && context?.sourcePaneContentID == next?.sourcePaneContentID
      && context?.contextGeneration == next?.contextGeneration
    let previousFiles = sameOwner && self.mode == mode ? files : [:]
    let sameMode = self.mode == mode
    self.mode = mode
    stop()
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
    // Keep mounted previews during refresh; replacing them with spinners rebuilds text layout.
    files = previousFiles.filter { expanded.contains($0.key) }
    for path in expanded { load(path, provider: provider) }
    let currentEpoch = epoch
    do {
      let result = try await provider.statistics(next, mode)
      guard !Task.isCancelled, epoch == currentEpoch else { return }
      statistics = result
    } catch {
      guard !Task.isCancelled, epoch == currentEpoch else { return }
      statisticsFailed = true
    }
  }

  func toggle(_ path: String, fileCount: Int, provider: GitSidebarDiffProvider) {
    guard context != nil else { return }
    if expanded.contains(path) {
      collapse(path)
    } else {
      if fileCount > 20 { for other in expanded { collapse(other) } }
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

  func stop() {
    epoch = UUID()
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    files.removeAll()
    statistics.removeAll()
    failures.removeAll()
    statisticsFailed = false
  }

  private func collapse(_ path: String) {
    expanded.remove(path)
    tasks.removeValue(forKey: path)?.cancel()
    files.removeValue(forKey: path)
    failures.removeValue(forKey: path)
  }

  private func load(_ path: String, provider: GitSidebarDiffProvider) {
    guard let context, let relativePath = RepositoryRelativePath(rawValue: path) else { return }
    let currentEpoch = epoch
    let mode = mode
    tasks[path] = Task { [weak self] in
      do {
        let file = try await provider.file(context, relativePath, mode)
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.expanded.contains(path) else { return }
        self.files[path] = file
        self.tasks[path] = nil
      } catch {
        guard let self, !Task.isCancelled, self.epoch == currentEpoch, self.expanded.contains(path) else { return }
        self.failures[path] = "Could not load this diff. Collapse and reopen to retry."
        self.tasks[path] = nil
      }
    }
  }
}
