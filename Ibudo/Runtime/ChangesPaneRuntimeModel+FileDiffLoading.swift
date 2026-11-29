import Foundation
import IbudoCore
import IbudoServices

extension ChangesPaneRuntimeModel {
  @discardableResult
  func requestFileDiff(_ path: RepositoryRelativePath, revealContext: Bool = false) -> Bool {
    if isApplyingAutomaticRefresh,
      baseSnapshot?.document.files.contains(where: { $0.displayPath == path.rawValue }) == true {
      deferredFileDiffPaths.insert(path)
      return true
    }
    guard isWorkingTreeSource,
      fileDiffTasks[path] == nil,
      var request = currentDiffRequest,
      owns(generation: request.generation, requestID: request.requestID),
      let snapshot = baseSnapshot,
      snapshot.document.fileRail?.rows.contains(where: { $0.path == path }) == true,
      let index = snapshot.document.files.firstIndex(where: { $0.displayPath == path.rawValue }),
      (snapshot.document.files[index].loadState == .unloaded
        || snapshot.document.files[index].fallback == .unavailable(reason: "git_changes_file_acquisition_failed") || revealContext)
    else { return false }

    request = requestIncludingCommentContext(request, path: path)
    let dependencies = currentDiffDependencies ?? dependencies
    if snapshot.document.files[index].loadState != nil
      || snapshot.document.files[index].fallback == .unavailable(reason: "git_changes_file_acquisition_failed") {
      replaceFile(at: index, with: loadingFile(from: snapshot.document.files[index]), render: false)
    }
    let readID = UUID()
    fileDiffRequestIDs[path] = readID
    fileDiffTasks[path] = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if fileDiffRequestIDs[path] == readID {
          fileDiffRequestIDs[path] = nil
          fileDiffTasks[path] = nil
        }
      }
      do {
        var acquisition = request
        var acquired = try await dependencies.acquireFileDiff(acquisition, path)
        try Task.checkCancellation()
        // A comment can request wider context while an earlier file read is in flight.
        while owns(generation: request.generation, requestID: request.requestID),
          requestIncludingCommentContext(request, path: path).contextLines > acquisition.contextLines {
          acquisition = requestIncludingCommentContext(request, path: path)
          acquired = try await dependencies.acquireFileDiff(acquisition, path)
          try Task.checkCancellation()
        }
        guard owns(generation: request.generation, requestID: request.requestID), fileDiffRequestIDs[path] == readID,
          let current = baseSnapshot,
          let currentIndex = current.document.files.firstIndex(where: {
            $0.displayPath == path.rawValue
          })
        else { return }
        let placeholder = current.document.files[currentIndex]
        recordDiagnostic(phase: .acquisition, result: .succeeded,
          requestID: request.requestID, diagnosticCode: "git_changes_file_diff_acquired",
          fileIdentity: ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: path.rawValue))
        replaceFile(
          at: currentIndex, with: loadedFile(acquired, retaining: placeholder), render: true)
      } catch {
        let cancelled = error is CancellationError || (error as? GitChangesDiffError) == .cancelled
        let diagnosticCode: String
        switch error as? GitChangesDiffError {
        case .cancelled: diagnosticCode = "git_changes_file_diff_cancelled"
        case .timeout: diagnosticCode = "git_changes_file_diff_timeout"
        case .commandFailed: diagnosticCode = "git_changes_file_diff_command_failed"
        default:
          diagnosticCode = cancelled ? "git_changes_file_diff_cancelled" : "git_changes_file_diff_failed"
        }
        recordDiagnostic(
          phase: .acquisition, result: cancelled ? .cancelled : .failed,
          requestID: request.requestID, documentID: request.documentID,
          generation: request.generation, diagnosticCode: diagnosticCode)
        guard owns(generation: request.generation, requestID: request.requestID), fileDiffRequestIDs[path] == readID,
          let current = baseSnapshot,
          let currentIndex = current.document.files.firstIndex(where: {
            $0.displayPath == path.rawValue && $0.loadState == .loading
          })
        else { return }
        let file = current.document.files[currentIndex]
        replaceFile(
          at: currentIndex,
          with: cancelled
            ? replacingFile(file, hunks: nil, fallback: nil, loadState: .unloaded)
            : unavailableFile(from: file),
          render: !cancelled)
      }
    }
    return true
  }

  func cancelFileDiffReads() {
    for (index, file) in (baseSnapshot?.document.files ?? []).enumerated() where file.loadState == .loading {
      replaceFile(at: index, with: replacingFile(file, hunks: nil, fallback: nil, loadState: .unloaded), render: false)
    }
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    fileDiffRequestIDs.removeAll()
  }

  func requestIncludingCommentContext(_ request: GitChangesDiffRequest, path: RepositoryRelativePath) -> GitChangesDiffRequest {
    var request = request
    request.contextLines = commentOwner()?.comments.compactMap { comment -> Int? in
      guard let provenance = comment.diffProvenance, let captured = provenance.changesContext,
        captured.repositoryID == capturedRepositoryID,
        captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
        captured.selectedFile == path.rawValue,
        comment.matchesLiveRemoteTarget(commentDependencies.commentTarget())
      else { return nil }
      return provenance.contextLines
    }.max() ?? 3
    return request
  }

  func hydrateRetainedFiles(in metadata: GitChangesDiffSnapshot, request: GitChangesDiffRequest,
    dependencies: ChangesPaneRuntimeDependencies) async throws -> GitChangesDiffSnapshot {
    guard let retained = baseSnapshot, retained.sourceMode == metadata.sourceMode else { return metadata }
    let paths = Set(retained.document.files.filter { $0.loadState == nil }.map(\.displayPath))
    var hydrated: [String: DiffFile] = [:]
    var contextLines: [String: Int] = [:]
    // Keep readable files mounted until the new generation has their replacement content.
    while let next = metadata.document.files.first(where: { file in
      guard file.loadState != nil, paths.contains(file.displayPath),
        let path = RepositoryRelativePath(rawValue: file.displayPath) else { return false }
      return hydrated[file.displayPath] == nil
        || requestIncludingCommentContext(request, path: path).contextLines > (contextLines[file.displayPath] ?? 3)
    }), let path = RepositoryRelativePath(rawValue: next.displayPath) {
      let acquisition = requestIncludingCommentContext(request, path: path)
      let file = try await dependencies.acquireFileDiff(acquisition, path)
      try Task.checkCancellation()
      guard owns(generation: request.generation, requestID: request.requestID) else { throw CancellationError() }
      hydrated[next.displayPath] = loadedFile(file, retaining: next)
      contextLines[next.displayPath] = acquisition.contextLines
    }
    guard !hydrated.isEmpty else { return metadata }
    let files = metadata.document.files.map { hydrated[$0.displayPath] ?? $0 }
    var rail = metadata.document.fileRail
    for file in hydrated.values { rail = updatedFileRail(rail, with: file) }
    let document = DiffDocument(documentID: metadata.document.documentID, sourceKey: metadata.document.sourceKey,
      generation: metadata.document.generation, files: files, summary: metadata.document.summary,
      renderPolicy: metadata.document.renderPolicy, capabilities: metadata.document.capabilities, fileRail: rail)
    return replacingSnapshot(metadata, document: document, actions: metadata.fileActionsByID)
  }

  func replaceFile(at index: Int, with file: DiffFile, render: Bool) {
    guard let snapshot = baseSnapshot, snapshot.document.files.indices.contains(index) else {
      return
    }
    var files = snapshot.document.files
    files[index] = file
    let document = DiffDocument(
      documentID: snapshot.document.documentID, sourceKey: snapshot.document.sourceKey,
      generation: snapshot.document.generation, files: files, summary: snapshot.document.summary,
      renderPolicy: snapshot.document.renderPolicy, capabilities: snapshot.document.capabilities,
      fileRail: updatedFileRail(snapshot.document.fileRail, with: file))
    baseSnapshot = replacingSnapshot(
      snapshot, document: document, actions: snapshot.fileActionsByID)
    projectPendingFileOperations(render: false)
    if render { publishFileUpdate(file) }
  }

  func updatedFileRail(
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
      file, hunks: nil, fallback: .unavailable(reason: "git_changes_file_acquisition_failed"), loadState: nil)
  }

  func loadedFile(_ file: DiffFile, retaining placeholder: DiffFile) -> DiffFile {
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
