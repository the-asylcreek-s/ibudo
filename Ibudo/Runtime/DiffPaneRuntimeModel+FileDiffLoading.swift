import Foundation
import IbudoCore
import IbudoServices

extension DiffPaneRuntimeModel {
  @discardableResult
  func requestFileDiff(_ path: RepositoryRelativePath, revealContext: Bool = false) -> Bool {
    if !isWorkingTreeSource { return requestCapturedFileDiff(path) }
    if isApplyingAutomaticRefresh,
      baseSnapshot?.document.files.contains(where: { $0.displayPath == path.rawValue }) == true {
      deferredFileDiffPaths.insert(path)
      return true
    }
    let failed = DiffFallback.unavailable(reason: "git_diff_file_acquisition_failed")
    guard isWorkingTreeSource,
      fileDiffTasks[path] == nil,
      var request = currentDiffRequest,
      owns(generation: request.generation, requestID: request.requestID),
      let snapshot = baseSnapshot,
      snapshot.document.fileRail?.rows.contains(where: { $0.path == path }) == true
    else { return false }
    let laneFiles = snapshot.document.files.filter { $0.displayPath == path.rawValue }
    guard !laneFiles.isEmpty,
      revealContext || laneFiles.contains(where: { $0.loadState == .unloaded || $0.fallback == failed })
    else { return false }

    request = requestIncludingCommentContext(request, path: path)
    let dependencies = currentDiffDependencies ?? dependencies
    for file in laneFiles where file.loadState != nil || file.fallback == failed {
      replaceFile(fileID: file.fileID, with: loadingFile(from: file), render: false)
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
          let current = baseSnapshot
        else { return }
        let placeholders = current.document.files.filter { $0.displayPath == path.rawValue }
        guard !placeholders.isEmpty else { return }
        recordDiagnostic(phase: .acquisition, result: .succeeded,
          requestID: request.requestID, diagnosticCode: "git_diff_file_diff_acquired",
          fileIdentity: DiffPaneRuntimeDiagnostic.repositoryIdentity(for: path.rawValue))
        // Publish once with every lane applied, so a half-loaded document cannot land last.
        let files = loadedLaneFiles(acquired, retaining: placeholders)
        for file in files { replaceFile(fileID: file.fileID, with: file, render: false) }
        if let last = files.last { publishFileUpdate(last) }
      } catch {
        let cancelled = error is CancellationError || (error as? GitWorkingTreeDiffError) == .cancelled
        let diagnosticCode: String
        switch error as? GitWorkingTreeDiffError {
        case .cancelled: diagnosticCode = "git_diff_file_diff_cancelled"
        case .timeout: diagnosticCode = "git_diff_file_diff_timeout"
        case .commandFailed: diagnosticCode = "git_diff_file_diff_command_failed"
        default:
          diagnosticCode = cancelled ? "git_diff_file_diff_cancelled" : "git_diff_file_diff_failed"
        }
        recordDiagnostic(
          phase: .acquisition, result: cancelled ? .cancelled : .failed,
          requestID: request.requestID, documentID: request.documentID,
          generation: request.generation, diagnosticCode: diagnosticCode)
        guard owns(generation: request.generation, requestID: request.requestID), fileDiffRequestIDs[path] == readID,
          let current = baseSnapshot
        else { return }
        var replaced: DiffFile?
        for file in current.document.files where file.displayPath == path.rawValue && file.loadState == .loading {
          let next = cancelled
            ? replacingFile(file, hunks: nil, fallback: nil, loadState: .unloaded)
            : unavailableFile(from: file)
          replaceFile(fileID: file.fileID, with: next, render: false)
          replaced = next
        }
        if !cancelled, let replaced { publishFileUpdate(replaced) }
      }
    }
    return true
  }

  /// Reads a file that a commit, stash or branch diff over the read bound listed without content.
  /// A file whose own patch is over the bound gets the too-large fallback.
  private func requestCapturedFileDiff(_ path: RepositoryRelativePath) -> Bool {
    let failed = DiffFallback.unavailable(reason: "git_diff_file_acquisition_failed")
    guard fileDiffTasks[path] == nil, let source = capturedDiffSource, let requestID,
      let document = baseSnapshot?.document,
      let visible = document.files.first(where: { $0.displayPath == path.rawValue }),
      visible.loadState == .unloaded || visible.fallback == failed
    else { return false }
    let generation = generation
    let dependencies = commentDocumentDependencies ?? dependencies
    replaceFile(fileID: visible.fileID, with: loadingFile(from: visible), render: false)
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
      var next: DiffFile
      do {
        next = try await dependencies.acquireCapturedDiff(GitCapturedDiffRequest(
          repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID, requestID: GitRequestID(UUID().uuidString),
          documentID: document.documentID, generation: generation, source: source, path: path,
          oldPath: visible.oldDisplayPath.flatMap(RepositoryRelativePath.init(rawValue:)))
        ).contextFile(for: visible)
        try Task.checkCancellation()
      } catch GitCapturedDiffError.outputBound {
        next = GitCapturedDiffService.tooLargeFile(visible)
      } catch {
        // Only this task's own cancellation returns the file to unloaded. A cancellation from the
        // transport while the task is live fails visibly, or the renderer would wait on it forever.
        next = Task.isCancelled
          ? replacingFile(visible, hunks: nil, fallback: nil, loadState: .unloaded) : unavailableFile(from: visible)
      }
      guard owns(generation: generation, requestID: requestID), fileDiffRequestIDs[path] == readID,
        baseSnapshot?.document.files.contains(where: { $0.fileID == visible.fileID }) == true
      else { return }
      replaceFile(fileID: visible.fileID, with: next, render: false)
      if next.loadState == nil { publishFileUpdate(next) }
    }
    return true
  }

  /// Pairs acquired lane diffs with a path's placeholders by lane, keeping placeholder identities.
  /// A lane that no longer has changes reads as unavailable rather than loading forever.
  func loadedLaneFiles(_ acquired: [DiffFile], retaining placeholders: [DiffFile]) -> [DiffFile] {
    placeholders.map { placeholder in
      acquired.first(where: { $0.lane == placeholder.lane }).map { loadedFile($0, retaining: placeholder) }
        ?? unavailableFile(from: placeholder)
    }
  }

  func cancelFileDiffReads() {
    for file in baseSnapshot?.document.files ?? [] where file.loadState == .loading {
      replaceFile(fileID: file.fileID, with: replacingFile(file, hunks: nil, fallback: nil, loadState: .unloaded), render: false)
    }
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    fileDiffRequestIDs.removeAll()
  }

  func requestIncludingCommentContext(_ request: GitWorkingTreeDiffRequest, path: RepositoryRelativePath) -> GitWorkingTreeDiffRequest {
    var request = request
    request.contextLines = commentOwner()?.comments.compactMap { comment -> Int? in
      guard let provenance = comment.diffProvenance, let captured = provenance.diffContext,
        captured.repositoryID == capturedRepositoryID,
        captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
        captured.selectedFile == path.rawValue,
        comment.matchesLiveRemoteTarget(commentDependencies.commentTarget())
      else { return nil }
      return provenance.contextLines
    }.max() ?? 3
    return request
  }

  func hydrateRetainedFiles(in metadata: GitWorkingTreeDiffSnapshot, request: GitWorkingTreeDiffRequest,
    dependencies: DiffPaneRuntimeDependencies) async throws -> GitWorkingTreeDiffSnapshot {
    guard let retained = baseSnapshot else { return metadata }
    let paths = Set(retained.document.files.filter { $0.loadState == nil }.map(\.displayPath))
    var hydrated: [String: DiffFile] = [:]
    var contextLines: [String: Int] = [:]
    // Keep readable files mounted until the new generation has their replacement content.
    while let next = metadata.document.files.first(where: { file in
      guard file.loadState != nil, paths.contains(file.displayPath),
        let path = RepositoryRelativePath(rawValue: file.displayPath) else { return false }
      return hydrated[file.fileID] == nil
        || requestIncludingCommentContext(request, path: path).contextLines > (contextLines[file.displayPath] ?? 3)
    }), let path = RepositoryRelativePath(rawValue: next.displayPath) {
      let acquisition = requestIncludingCommentContext(request, path: path)
      let acquired = try await dependencies.acquireFileDiff(acquisition, path)
      try Task.checkCancellation()
      guard owns(generation: request.generation, requestID: request.requestID) else { throw CancellationError() }
      let placeholders = metadata.document.files.filter { $0.displayPath == next.displayPath }
      for file in loadedLaneFiles(acquired, retaining: placeholders) { hydrated[file.fileID] = file }
      contextLines[next.displayPath] = acquisition.contextLines
    }
    guard !hydrated.isEmpty else { return metadata }
    let files = metadata.document.files.map { hydrated[$0.fileID] ?? $0 }
    let rail = updatedFileRail(metadata.document.fileRail, files: files, paths: Set(hydrated.values.map(\.displayPath)))
    let document = DiffDocument(documentID: metadata.document.documentID, sourceKey: metadata.document.sourceKey,
      generation: metadata.document.generation, files: files, summary: metadata.document.summary,
      renderPolicy: metadata.document.renderPolicy, capabilities: metadata.document.capabilities, fileRail: rail)
    return replacingSnapshot(metadata, document: document, actions: metadata.fileActionsByID)
  }

  func replaceFile(fileID: String, with file: DiffFile, render: Bool) {
    guard let snapshot = baseSnapshot,
      let index = snapshot.document.files.firstIndex(where: { $0.fileID == fileID }) else { return }
    var files = snapshot.document.files
    files[index] = file
    let document = DiffDocument(
      documentID: snapshot.document.documentID, sourceKey: snapshot.document.sourceKey,
      generation: snapshot.document.generation, files: files, summary: snapshot.document.summary,
      renderPolicy: snapshot.document.renderPolicy, capabilities: snapshot.document.capabilities,
      fileRail: updatedFileRail(snapshot.document.fileRail, files: files, paths: [file.displayPath]))
    baseSnapshot = replacingSnapshot(
      snapshot, document: document, actions: snapshot.fileActionsByID)
    projectPendingFileOperations(render: false)
    if render { publishFileUpdate(file) }
  }

  /// Rail rows sum their path's lane counts.
  func updatedFileRail(
    _ rail: DiffFileRailSnapshot?,
    files: [DiffFile],
    paths: Set<String>
  ) -> DiffFileRailSnapshot? {
    guard let rail else { return rail }
    let rows = rail.rows.map { row in
      guard paths.contains(row.path.rawValue) else { return row }
      let laneFiles = files.filter { $0.displayPath == row.path.rawValue }
      guard let first = laneFiles.first else { return row }
      return
        (try? DiffFileRailRow(
          rowID: row.rowID, path: row.path, status: first.status,
          stagedState: row.stagedState, additions: laneFiles.reduce(0) { $0 + $1.stats.additions },
          deletions: laneFiles.reduce(0) { $0 + $1.stats.deletions }, isConflicted: row.isConflicted,
          isPending: row.isPending, contentState: laneFiles.contains { $0.fallback != nil } ? .fallback : .current,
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
      file, hunks: nil, fallback: .unavailable(reason: "git_diff_file_acquisition_failed"), loadState: nil)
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
