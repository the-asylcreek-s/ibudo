import IbudoCore

extension NativeChangesPaneState {
  var canRevertFiles: Bool {
    mode == .unstaged && canStageOrUnstageAll && support?.provider.revert != nil
      && support?.context.snapshot?.workingTree.hasConflicts == false
  }

  var revealReadyTarget: String? {
    guard let target = pendingScrollTarget, let file = document?.files.first(where: {
      $0.fileID == target || $0.hunks?.contains(where: { $0.hunkID == target }) == true
    }) else { return nil }
    guard !expanded.contains(file.fileID) || file.loadState == nil
      || conflictPreview.files[file.displayPath] != nil || conflictPreview.failures[file.displayPath] != nil else { return nil }
    return target
  }

  var rows: [GitPanelChangeRow] {
    orderedFiles.map { file in
      let rail = document?.fileRail?.rows.first { $0.path.rawValue == file.displayPath }
      let changed = support?.context.snapshot?.workingTree.changedFiles.first { $0.path == file.displayPath }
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
      if (changed != nil && original.checkboxState == .unavailable) || file.status == .unmerged || document?.changesPane?.capabilities.availableSourceModes.count ?? 0 < 2 { checkbox = .unavailable }
      else {
        switch rail?.stagedState {
        case .staged: checkbox = .checked
        case .partial: checkbox = .mixed
        default: checkbox = .unchecked
        }
      }
      return GitPanelChangeRow(id: file.fileID, path: file.displayPath, title: original.title,
        detail: original.detail, status: original.status, statusTitle: original.statusTitle,
        pendingTitle: rail?.isPending == true ? "Updating" : nil, checkboxState: checkbox,
        actionIDs: [], canStage: canMutateFile(file.displayPath) && rail?.stageActionID != nil,
        canUnstage: canMutateFile(file.displayPath) && rail?.unstageActionID != nil)
    }
  }

  var statistics: [String: DiffStats] {
    var result = fileStatistics
    for file in document?.files ?? [] where file.loadState == nil && result[file.displayPath] == nil {
      result[file.displayPath] = file.stats
    }
    return result
  }

  func count(for mode: DiffLaneIdentity) -> Int {
    support?.context.snapshot?.workingTree.changedFiles.filter { GitSidebarDiffState.includes($0, mode: mode) }.count
      ?? (self.mode == mode ? document?.files.count ?? 0 : 0)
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
