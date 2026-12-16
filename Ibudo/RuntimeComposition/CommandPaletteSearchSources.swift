import Foundation
import IbudoCommands
import IbudoCore

/// Revisions are checked on publication; only a change of location invalidates retained rows.
struct CommandPaletteSourceIdentity: Hashable {
  /// `CommandPaletteOwner.usageOwner`: two servers can share a repository or folder path.
  let owner: String?
  /// File rows carry the focused pane's Neovim target, so a focus change invalidates them.
  let focusedPane: PaneContentID?
  let repository: GitRepositoryID?
  let fileRootPath: String?
  let filePane: PaneContentID?
}

/// Rows that only change when the palette opens or a source refreshes, so typing reuses them.
struct CommandPaletteRowCacheKey: Equatable {
  let owner: String?
  let session: Int
  let revision: Int
  let context: ActionContextSnapshot
  let scopeID: String?
  let composerDraft: ComposerDraft?
  let remoteServersRevision: Int
}

@MainActor
final class CommandPaletteSearchSources {
  private(set) var generation = 0
  private var identity: CommandPaletteSourceIdentity?
  private var branchSearch: (snapshot: GitBranchSearchSnapshot?, input: CommandPaletteGitBranchInput?)?
  var branches: GitBranchSearchSnapshot? { branchSearch?.snapshot }
  var files: [RootSearchRow] = []
  var publishedSlowRows: [RootSearchRow] = []
  private var nonFileRowCache: (key: CommandPaletteRowCacheKey, rows: [RootSearchRow])?
  private var githubRowCache: (key: CommandPaletteRowCacheKey, rows: [RootSearchRow])?

  func nonFileRows(key: CommandPaletteRowCacheKey, build: () -> [RootSearchRow]) -> [RootSearchRow] {
    if let nonFileRowCache, nonFileRowCache.key == key { return nonFileRowCache.rows }
    let rows = build()
    nonFileRowCache = (key, rows)
    return rows
  }

  func githubRows(key: CommandPaletteRowCacheKey, build: () -> [RootSearchRow]) -> [RootSearchRow] {
    if let githubRowCache, githubRowCache.key == key { return githubRowCache.rows }
    let rows = build()
    githubRowCache = (key, rows)
    return rows
  }

  func setBranches(_ snapshot: GitBranchSearchSnapshot?, input: CommandPaletteGitBranchInput?) {
    branchSearch = (snapshot, input)
  }

  /// The last search's branch candidates while the repository is the same, so typing re-filters
  /// them and a branch refresh keeps their row IDs (and the selection) until the git phase answers.
  /// Rows are materialized against live branch state, so a deleted branch shows disabled until then.
  func branchCandidates(for input: CommandPaletteGitBranchInput?, owner: String?) -> [RootSearchRow] {
    // Two servers can hold a repository at the same path, so the candidates must come from this owner.
    guard let branchSearch, identity?.owner == owner,
      branchSearch.input?.repositoryID == input?.repositoryID
    else { return [] }
    return (branchSearch.snapshot?.candidates ?? []).scopingUsage(toOwner: owner)
  }

  // The caller re-filters this bounded cache for every new query.
  func retainedCandidates(identity: CommandPaletteSourceIdentity) -> [RootSearchRow] {
    guard self.identity == identity else { return [] }
    return publishedSlowRows
  }

  /// Retention follows the location only: a context change such as staging a file leaves the rows valid.
  func begin(identity: CommandPaletteSourceIdentity) -> Int {
    generation += 1
    if self.identity != identity {
      branchSearch = nil
      files = []
      publishedSlowRows = []
    }
    self.identity = identity
    return generation
  }
  static func enrich(
    git: @escaping @Sendable () async throws -> GitBranchSearchSnapshot?,
    files: (@Sendable () async throws -> CommandPaletteFileSearchResult)?,
    receive: @MainActor (CommandPaletteSourceCompletion) async -> Bool
  ) async {
    await withTaskGroup(of: CommandPaletteSourceCompletion.self) { group in
      group.addTask {
        let start = ContinuousClock().now
        do {
          let snapshot = try await git()
          try Task.checkCancellation()
          return .git(snapshot, elapsed(since: start))
        } catch is CancellationError {
          return .cancelled("git")
        } catch { return .failed("git") }
      }
      if let files {
        group.addTask {
          let start = ContinuousClock().now
          do {
            let result = try await files()
            try Task.checkCancellation()
            return .files(result, elapsed(since: start))
          } catch is CancellationError {
            return .cancelled("files")
          } catch { return .failed("files") }
        }
      }
      for await completion in group {
        if !(await receive(completion)) { group.cancelAll() }
      }
    }
  }

  private nonisolated static func elapsed(since start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: ContinuousClock().now).components
    return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
  }

}

/// Each source finishes independently. Failed sources leave their accepted rows intact.
enum CommandPaletteSourceCompletion: Sendable {
  case git(GitBranchSearchSnapshot?, Double)
  case files(CommandPaletteFileSearchResult, Double)
  case failed(String)
  case cancelled(String)

  var phase: String {
    switch self {
    case .git: "git"
    case .files: "files"
    case .failed(let phase), .cancelled(let phase): phase
    }
  }
}

struct CommandPaletteFileSearchResult: Sendable {
  var rows: [RootSearchRow] = []
  var remoteSection: RootSearchSection?
  /// The index the rows were ranked from, to check it is still the one the owner holds.
  var snapshot: PaletteFileSnapshot?
}
