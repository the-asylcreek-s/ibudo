import IbudoCore
import SwiftUI

/// The sidebar's read-only scope (a commit or a branch). One captured document carries every
/// file's hunks, unless the diff was over the read bound: then it lists files, and each is read when
/// shown. Viewed marks belong to this source only.
@MainActor @Observable
final class GitSidebarCapturedDiffState {
  struct Key: Equatable {
    let repositoryID: GitRepositoryID
    let source: CapturedDiffSource
  }

  private(set) var key: Key?
  private(set) var document: DiffDocument?
  private(set) var failure: String?
  /// What the last branch read resolved.
  private(set) var branchResolution: GitBranchDiffResolution?
  /// Branch only, not persisted: diff the snapshots without a merge base. A new source resets it.
  private(set) var comparesDirectly = false
  /// Bumped to make the view read the same source again (Refresh, Compare directly).
  private(set) var reloadToken = 0
  private(set) var expanded: Set<String> = []
  /// The file shown when only one is.
  var selectedPath: String?
  /// A branch can move while the panel does not show it.
  @ObservationIgnored private var mayBeOutdated = false
  /// Listed files read since the document loaded, by file ID.
  private var loadedFiles: [String: DiffFile] = [:]
  private var reviewed: [String: String] = [:]
  @ObservationIgnored private var syntaxStates: [String: GitSidebarSyntaxState] = [:]

  var paths: [String] { NativeDiffPaneState.orderedPaths(in: document) }

  func files(at path: String) -> [DiffFile] {
    (document?.files ?? []).filter { $0.displayPath == path }.map { loadedFiles[$0.fileID] ?? $0 }
  }

  /// Reads a listed file. A failed read shows the unavailable fallback until the scope reloads.
  func loadFile(_ file: DiffFile, context: GitFocusedRepoContext?, provider: GitSidebarDiffProvider) async {
    guard let context, let key, file.loadState != nil, loadedFiles[file.fileID] == nil,
      let read = provider.capturedFile else { return }
    let token = reloadToken
    let loaded: DiffFile
    do {
      loaded = try await read(context, key.source, comparesDirectly, file)
    } catch is CancellationError {
      return
    } catch {
      // The row and the check of the marks can both read this file.
      guard loadedFiles[file.fileID] == nil else { return }
      loaded = DiffFile(
        fileID: file.fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath, status: file.status,
        stats: file.stats, language: nil, isBinary: false, isGenerated: false, sizeClass: file.sizeClass,
        sizeReasons: [], hunks: nil, fallback: .unavailable(reason: Self.fileReadFailure), lane: file.lane)
    }
    guard !Task.isCancelled, self.key == key, reloadToken == token,
      document?.files.contains(where: { $0.fileID == file.fileID }) == true else { return }
    loadedFiles[file.fileID] = loaded
    dropOutdatedMark(file.displayPath)
  }

  private static let fileReadFailure = "git_diff_file_acquisition_failed"

  /// Drops the mark of a file that is gone or no longer has the content that was marked. A file that
  /// is not read, or could not be, keeps its mark.
  private func dropOutdatedMark(_ path: String) {
    guard let fingerprint = reviewed[path] else { return }
    let files = files(at: path)
    guard !files.contains(where: {
      $0.loadState != nil || $0.fallback == .unavailable(reason: Self.fileReadFailure)
    }) else { return }
    if GitSidebarDiffState.reviewFingerprint(files) != fingerprint { reviewed[path] = nil }
  }

  /// Reads the source unless it is already loaded; a different repository or source starts over. A
  /// branch shown before stays on screen while it is read again.
  func load(context: GitFocusedRepoContext?, source: CapturedDiffSource, provider: GitSidebarDiffProvider) async {
    guard let context, let read = provider.capturedDocument else {
      failure = "This scope is unavailable."
      return
    }
    let next = Key(repositoryID: context.repositoryID, source: source)
    if key != next {
      reset()
      key = next
    }
    guard document == nil || (mayBeOutdated && source.isBranch) else {
      await readMarkedFiles(context: context, provider: provider)
      return
    }
    failure = nil
    // Only the view's own cancellation discards the result; the view reruns the task then. A
    // provider that gives up while this task is alive (a brief retarget) is retried, because
    // commit scope has no Refresh button to recover from a failure.
    for attempt in 1...Self.abandonedReadAttempts {
      do {
        let loaded = try await read(context, source, comparesDirectly)
        guard !Task.isCancelled, key == next else { return }
        show(loaded)
        return
      } catch is CancellationError where attempt < Self.abandonedReadAttempts {
        try? await Task.sleep(for: Self.abandonedReadRetryDelay)
        guard !Task.isCancelled, key == next else { return }
      } catch {
        guard !Task.isCancelled, key == next, document == nil else { return }
        failure = source.isBranch ? "Could not load the branch diff." : "Could not load this commit."
        return
      }
    }
  }

  private func show(_ read: GitSidebarCapturedRead) {
    // File IDs belong to one document. A new token drops reads made for the old one and has the
    // view load again, which checks the marks.
    if document != nil || !reviewed.isEmpty {
      loadedFiles.removeAll()
      reloadToken += 1
    }
    document = read.document
    branchResolution = read.branch
    mayBeOutdated = false
    expanded.formIntersection(paths)
    for path in reviewedPaths { dropOutdatedMark(path) }
  }

  /// Checks the marks of listed files that no row shows.
  private func readMarkedFiles(context: GitFocusedRepoContext, provider: GitSidebarDiffProvider) async {
    for file in document?.files ?? [] where reviewed[file.displayPath] != nil {
      await loadFile(file, context: context, provider: provider)
    }
  }

  /// The panel stopped showing this. Everything it read stays.
  func leave() { mayBeOutdated = true }

  private static let abandonedReadAttempts = 3
  private static let abandonedReadRetryDelay: Duration = .milliseconds(250)

  /// Drops the document and everything derived from it: expansion, viewed marks, highlighting.
  private func reset() {
    key = nil
    document = nil
    loadedFiles.removeAll()
    failure = nil
    branchResolution = nil
    comparesDirectly = false
    expanded.removeAll()
    selectedPath = nil
    reviewed.removeAll()
    syntaxStates.values.forEach { $0.stop() }
    syntaxStates.removeAll()
  }

  /// Reads the source again; a branch re-resolves Automatic and the merge base.
  func reload() {
    document = nil
    loadedFiles.removeAll()
    failure = nil
    reloadToken += 1
  }

  func compareDirectly() {
    comparesDirectly = true
    reload()
  }

  func toggle(_ path: String) {
    if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
  }

  func toggleAll(paths: [String]) {
    expanded = expanded.isEmpty ? Set(paths.prefix(GitSidebarDiffState.multiFileLimit)) : []
  }

  /// One file at a time: the shown file is the only expanded one.
  func expandOnly(_ path: String) {
    expanded = [path]
  }

  var reviewedPaths: Set<String> { Set(reviewed.keys) }

  func canMarkReviewed(_ path: String) -> Bool {
    GitSidebarDiffState.reviewFingerprint(files(at: path)) != nil
  }

  func toggleReviewed(_ path: String) {
    if reviewed[path] != nil {
      reviewed[path] = nil
    } else {
      reviewed[path] = GitSidebarDiffState.reviewFingerprint(files(at: path))
    }
  }

  func toggleAllReviewed() {
    guard reviewed.isEmpty else {
      reviewed.removeAll()
      return
    }
    for path in paths { reviewed[path] = GitSidebarDiffState.reviewFingerprint(files(at: path)) }
  }

  func syntaxState(for path: String) -> GitSidebarSyntaxState {
    if let state = syntaxStates[path] { return state }
    let state = GitSidebarSyntaxState()
    syntaxStates[path] = state
    return state
  }
}

extension GitPanelChangeRow {
  /// A row for a read-only scope: no checkbox and no staging state.
  static func readOnly(_ file: DiffFile) -> GitPanelChangeRow {
    let status: GitFileStatus =
      switch file.status {
      case .added: .added
      case .deleted: .deleted
      case .renamed: .renamed
      case .copied: .copied
      case .unmerged: .conflicted
      default: .modified
      }
    let row = GitPanelModel.row(
      for: GitChangedFile(path: file.displayPath, oldPath: file.oldDisplayPath, status: status), pending: nil)
    return GitPanelChangeRow(
      id: file.displayPath, path: file.displayPath, title: row.title, detail: row.detail, status: row.status,
      statusTitle: row.statusTitle, pendingTitle: nil, checkboxState: .unavailable, actionIDs: [],
      canStage: false, canUnstage: false)
  }
}

extension GitSidebarDiffProvider {
  /// A provider for a read-only scope: no staging, reverting or conflicts.
  /// Context reads the scope's source again for one file. Comments anchor to the scope's document.
  func readOnly(source: CapturedDiffSource, direct: Bool, document: DiffDocument?,
    includesWorkingTree: Bool = false) -> GitSidebarDiffProvider {
    var provider = self
    provider.applyHunk = nil
    provider.revert = nil
    provider.conflictFile = nil
    provider.conflictAction = nil
    provider.contextFile = nil
    if let read = capturedContextFile {
      provider.contextFile = { context, path, _, lines in
        guard let visible = document?.files.first(where: { $0.displayPath == path.rawValue }) else {
          throw CancellationError()
        }
        return try await read(context, source, direct, visible, lines)
      }
    }
    provider.images = nil
    if let images, let document, let read = capturedImage {
      provider.images = GitImagePreviewSource(scope: document.sourceKey, cache: images.cache) { context, file, known in
        try await read(context, file, includesWorkingTree, known)
      }
    }
    let comments = capturedCommentSession
    provider.commentSession = { context, file, lines in
      document.flatMap { comments(context, source, $0, file, lines) }
    }
    return provider
  }
}
