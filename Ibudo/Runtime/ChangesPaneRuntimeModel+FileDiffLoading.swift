import Foundation
import IbudoCore
import IbudoServices

extension ChangesPaneRuntimeModel {
  @discardableResult
  func requestFileDiff(_ path: RepositoryRelativePath) -> Bool {
    guard isWorkingTreeSource,
      fileDiffTasks[path] == nil,
      let request = currentDiffRequest,
      owns(generation: request.generation, requestID: request.requestID),
      let snapshot = baseSnapshot,
      snapshot.document.fileRail?.rows.contains(where: { $0.path == path }) == true,
      let index = snapshot.document.files.firstIndex(where: { $0.displayPath == path.rawValue }),
      snapshot.document.files[index].loadState == .unloaded
    else { return false }

    let dependencies = currentDiffDependencies ?? dependencies
    replaceFile(at: index, with: loadingFile(from: snapshot.document.files[index]), render: false)
    fileDiffTasks[path] = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let acquired = try await dependencies.acquireFileDiff(request, path)
        try Task.checkCancellation()
        guard owns(generation: request.generation, requestID: request.requestID),
          let current = baseSnapshot,
          let currentIndex = current.document.files.firstIndex(where: {
            $0.displayPath == path.rawValue && $0.loadState == .loading
          })
        else { return }
        let placeholder = current.document.files[currentIndex]
        replaceFile(
          at: currentIndex, with: loadedFile(acquired, retaining: placeholder), render: true)
      } catch is CancellationError {
      } catch {
        guard owns(generation: request.generation, requestID: request.requestID),
          let current = baseSnapshot,
          let currentIndex = current.document.files.firstIndex(where: {
            $0.displayPath == path.rawValue && $0.loadState == .loading
          })
        else { return }
        replaceFile(
          at: currentIndex,
          with: unavailableFile(from: current.document.files[currentIndex]),
          render: true)
      }
      if owns(generation: request.generation, requestID: request.requestID) {
        fileDiffTasks[path] = nil
      }
    }
    return true
  }

  private func replaceFile(at index: Int, with file: DiffFile, render: Bool) {
    guard let snapshot = baseSnapshot, snapshot.document.files.indices.contains(index) else {
      return
    }
    var files = snapshot.document.files
    let replacedFile = files[index]
    files[index] = file
    let summary = DiffDocumentSummary(
      filesChanged: snapshot.document.summary.filesChanged,
      additions: snapshot.document.summary.additions - replacedFile.stats.additions
        + file.stats.additions,
      deletions: snapshot.document.summary.deletions - replacedFile.stats.deletions
        + file.stats.deletions)
    let document = DiffDocument(
      documentID: snapshot.document.documentID, sourceKey: snapshot.document.sourceKey,
      generation: snapshot.document.generation, files: files, summary: summary,
      renderPolicy: snapshot.document.renderPolicy, capabilities: snapshot.document.capabilities,
      fileRail: updatedFileRail(snapshot.document.fileRail, with: file))
    baseSnapshot = replacingSnapshot(
      snapshot, document: document, actions: snapshot.fileActionsByID)
    projectPendingFileOperations(render: false)
    if render { publishFileUpdate(file) }
  }

  private func updatedFileRail(
    _ rail: DiffFileRailSnapshot?,
    with file: DiffFile
  ) -> DiffFileRailSnapshot? {
    guard let rail, let path = RepositoryRelativePath(rawValue: file.displayPath) else {
      return rail
    }
    let rows = rail.rows.map { row in
      guard row.path == path else { return row }
      return
        (try? DiffFileRailRow(
          rowID: row.rowID, path: row.path, status: file.status,
          stagedState: row.stagedState, additions: file.stats.additions,
          deletions: file.stats.deletions, isConflicted: row.isConflicted,
          isPending: row.isPending, contentState: file.fallback == nil ? .current : .fallback,
          stageActionID: row.stageActionID, unstageActionID: row.unstageActionID)) ?? row
    }
    return try? DiffFileRailSnapshot(
      rows: rows, isVisible: rail.isVisible, filterText: rail.filterText,
      selectedPath: rail.selectedPath)
  }

  private func loadingFile(from file: DiffFile) -> DiffFile {
    replacingFile(file, hunks: nil, fallback: nil, loadState: .loading)
  }

  private func unavailableFile(from file: DiffFile) -> DiffFile {
    replacingFile(
      file, hunks: nil, fallback: .unavailable(reason: "Diff unavailable"), loadState: nil)
  }

  private func loadedFile(_ file: DiffFile, retaining placeholder: DiffFile) -> DiffFile {
    DiffFile(
      fileID: placeholder.fileID, displayPath: placeholder.displayPath,
      oldDisplayPath: file.oldDisplayPath, status: file.status, stats: file.stats,
      language: file.language, isBinary: file.isBinary, isGenerated: file.isGenerated,
      sizeClass: file.sizeClass, sizeReasons: file.sizeReasons, hunks: file.hunks,
      fallback: file.fallback, lane: file.lane, loadState: nil)
  }

  private func replacingFile(
    _ file: DiffFile,
    hunks: [DiffHunk]?,
    fallback: DiffFallback?,
    loadState: DiffFileLoadState?
  ) -> DiffFile {
    DiffFile(
      fileID: file.fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language,
      isBinary: file.isBinary, isGenerated: file.isGenerated, sizeClass: file.sizeClass,
      sizeReasons: file.sizeReasons, hunks: hunks, fallback: fallback, lane: file.lane,
      loadState: loadState)
  }
}
