import IbudoCore

/// Rows derived from the document and support; reset whenever either changes.
struct NativeDiffRowIndex {
  let rows: [GitPanelChangeRow]
  let byPath: [String: GitPanelChangeRow]
}

extension NativeDiffPaneState {
  /// Revert restores the working tree to the index, so it needs unstaged changes and keeps staged work.
  var canRevertFiles: Bool {
    stagesAll && canStageOrUnstageAll && support?.provider.revert != nil
      && support?.context.snapshot?.workingTree.hasConflicts == false
  }

  /// A path scrolls to its section; a hunk ID scrolls to the hunk.
  var revealReadyTarget: String? {
    guard let target = pendingScrollTarget, let path = orderedPaths.contains(target) ? target
      : document?.files.first(where: { $0.hunks?.contains(where: { $0.hunkID == target }) == true })?.displayPath
    else { return nil }
    guard !expanded.contains(path) || files(at: path).allSatisfy({ $0.loadState == nil })
      || conflictPreview.files[path] != nil || conflictPreview.failures[path] != nil else { return nil }
    return target
  }

  var rows: [GitPanelChangeRow] { currentRowIndex.rows }

  func row(for path: String) -> GitPanelChangeRow? { currentRowIndex.byPath[path] }

  private var currentRowIndex: NativeDiffRowIndex {
    if let rowIndex { return rowIndex }
    let built = buildRowIndex()
    rowIndex = built
    return built
  }

  private func buildRowIndex() -> NativeDiffRowIndex {
    let railRows = Dictionary((document?.fileRail?.rows ?? []).map { ($0.path.rawValue, $0) },
      uniquingKeysWith: { first, _ in first })
    let changedFiles = Dictionary((support?.context.snapshot?.workingTree.changedFiles ?? []).map { ($0.path, $0) },
      uniquingKeysWith: { first, _ in first })
    let rows: [GitPanelChangeRow] = orderedPaths.compactMap { path in
      guard let file = files(at: path).first else { return nil }
      let rail = railRows[file.displayPath]
      let changed = changedFiles[file.displayPath]
      let status: GitFileStatus
      switch file.status {
      case .added: status = .added
      case .deleted: status = .deleted
      case .renamed: status = .renamed
      case .copied: status = .copied
      case .unmerged: status = .conflicted
      default: status = .modified
      }
      let original = GitPanelModel.row(for: changed ?? GitChangedFile(path: file.displayPath,
        oldPath: file.oldDisplayPath, status: status), pending: nil)
      let checkbox: GitPanelCheckboxState
      if (changed != nil && original.checkboxState == .unavailable) || file.status == .unmerged || !capabilities.mutatesWorkingTree { checkbox = .unavailable }
      else {
        switch rail?.stagedState {
        case .staged: checkbox = .checked
        case .partial: checkbox = .mixed
        default: checkbox = .unchecked
        }
      }
      return GitPanelChangeRow(id: path, path: file.displayPath, title: original.title,
        detail: original.detail, status: original.status, statusTitle: original.statusTitle,
        pendingTitle: rail?.isPending == true ? "Updating" : nil, checkboxState: checkbox,
        actionIDs: [], canStage: canMutateFile(file.displayPath) && rail?.stageActionID != nil,
        canUnstage: canMutateFile(file.displayPath) && rail?.unstageActionID != nil)
    }
    return NativeDiffRowIndex(rows: rows,
      byPath: Dictionary(rows.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }))
  }

  var statistics: [String: DiffStats] {
    var result = fileStatistics
    for path in orderedPaths where result[path] == nil {
      let laneFiles = files(at: path)
      guard laneFiles.allSatisfy({ $0.loadState == nil }) else { continue }
      result[path] = laneFiles.map(\.stats).reduce(DiffStats(additions: 0, deletions: 0)) {
        DiffStats(additions: $0.additions + $1.additions, deletions: $0.deletions + $1.deletions)
      }
    }
    return result
  }

  func canStageHunks(in file: DiffFile) -> Bool {
    canMutateFile(file.displayPath) && !isConflict(file)
  }

  private func canMutateFile(_ path: String) -> Bool {
    guard let support else { return false }
    return support.canMutate && !support.isBulkOperationPending && !support.pendingFilePaths.contains(path)
  }

  func checkboxAction(for row: GitPanelChangeRow) -> (() -> Void)? {
    guard canMutateFile(row.path), document?.capabilities.fileAction == true,
      let rail = document?.fileRail?.rows.first(where: { $0.path.rawValue == row.path }), !rail.isPending,
      let id = row.checkboxState == .checked ? rail.unstageActionID : rail.stageActionID else { return nil }
    return { [weak self] in self?.send(.invokeFileAction(DiffFileActionIntent(actionID: id))) }
  }

  func selectPath(_ path: String) {
    guard let path = RepositoryRelativePath(rawValue: path) else { return }
    selectFile(path)
  }
}
