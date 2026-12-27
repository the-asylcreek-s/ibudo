import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension GitFocusedRepoRuntimeStore {
  var sidebarDiffProvider: GitSidebarDiffProvider {
    var provider = GitSidebarDiffProvider(
      statistics: { [weak self] context in
        guard let self else { throw CancellationError() }
        let bundle = try self.sidebarBundle(context)
        let result = try await bundle.workingTreeDiff.acquireSidebarStatistics(self.sidebarRequest(context))
        guard try self.sidebarBundle(context) === bundle else { throw CancellationError() }
        return result
      },
      file: { [weak self] context, path, lane in
        guard let self else { throw CancellationError() }
        let bundle = try self.sidebarBundle(context)
        let result = try await bundle.workingTreeDiff.acquireSidebarFile(self.sidebarRequest(context), path: path, lane: lane)
        guard try self.sidebarBundle(context) === bundle else { throw CancellationError() }
        return result
      },
      performFileAction: { [weak self] context, path, action in
        guard let self else { return "The repository context is unavailable." }
        return self.performSidebarFileAction(context, path: path, action: action)
      })
    provider.memory = panelMemory.sidebarDiffs
    provider.allowsViewerFiles = allowsViewerFiles
    provider.allowsOwnerFilePreview = openSidebarFilePreview != nil
    provider.conflictFile = { [weak self] context, path in
      guard let self else { throw CancellationError() }
      return try await self.loadSidebarConflict(context, path: path)
    }
    provider.conflictAction = { [weak self] context, snapshot, action in
      guard let self else { throw CancellationError() }
      return try await self.performSidebarConflict(context, snapshot: snapshot, action: action)
    }
    provider.reconcileConflictHistory = { [weak self] context in
      self?.reconcileConflictHistory(context)
    }
    provider.diagnose = { [weak self] context, event in
      self?.recordSidebarDiagnostic(context, event)
    }
    provider.applyHunk = { [weak self] context, file, hunk, line in
      guard let self else { return "The repository context is unavailable." }
      return self.applySidebarHunk(context, file: file, hunk: hunk, anchorLine: line)
    }
    provider.revert = { [weak self] context, files in
      guard let self else { return "The repository context is unavailable." }
      return self.revertSidebarFiles(context, files: files)
    }
    provider.contextFile = { [weak self] context, path, lane, lines in
      guard let self else { throw CancellationError() }
      let bundle = try self.sidebarBundle(context)
      let result = try await bundle.workingTreeDiff.acquireSidebarFile(
        self.sidebarRequest(context), path: path, lane: lane, contextLines: lines)
      guard try self.sidebarBundle(context) === bundle else { throw CancellationError() }
      return result
    }
    provider.images = GitImagePreviewSource(
      scope: CapturedDiffSource.uncommittedDocumentSourceKey, cache: imagePreviews
    ) { [weak self] context, file, known in
      guard let self, let path = RepositoryRelativePath(rawValue: file.displayPath) else { throw CancellationError() }
      let request = self.sidebarRequest(context)
      return try await self.sidebarImage(context) {
        try await $0.read(request, path: path, lane: file.lane ?? .unstaged, known: known)
      }
    }
    provider.capturedImage = { [weak self] context, file, includesWorkingTree, known in
      guard let self else { throw CancellationError() }
      return try await self.sidebarImage(context) {
        try await $0.readCaptured(file, includesWorkingTree: includesWorkingTree,
          repositoryID: context.repositoryID, requestID: GitRequestID(UUID().uuidString), known: known)
      }
    }
    provider.commentSession = { [weak self] context, file, lines in
      self?.sidebarCommentSession(context, file: file, contextLines: lines)
    }
    provider.capturedDocument = { [weak self] context, source, direct in
      guard let self else { throw CancellationError() }
      return try await self.sidebarCapturedDocument(context, source: source, direct: direct)
    }
    provider.capturedContextFile = { [weak self] context, source, direct, visible, lines in
      guard let self else { throw CancellationError() }
      return try await self.sidebarCapturedContextFile(
        context, source: source, direct: direct, visible: visible, contextLines: lines)
    }
    provider.capturedFile = { [weak self] context, source, direct, visible in
      guard let self else { throw CancellationError() }
      return try await self.sidebarCapturedFile(context, source: source, direct: direct, visible: visible)
    }
    provider.capturedCommentSession = { [weak self] context, source, document, file, lines in
      self?.sidebarCommentSession(context, file: file, contextLines: lines, captured: (source, document.sourceKey))
    }
    provider.syntaxHighlight = { source, language in
      try await NativeSyntaxHighlighter.shared.highlight(source, language: language)
    }
    return provider
  }

  /// A read that failed because the repository moved on is cancelled, so the view keeps its image.
  private func sidebarImage(_ context: GitFocusedRepoContext,
    read: (GitImagePreviewReader) async throws -> GitImagePreviewRead) async throws -> GitImagePreviewRead {
    let bundle = try sidebarBundle(context)
    do {
      let result = try await read(bundle.imagePreview)
      guard try sidebarBundle(context) === bundle else { throw CancellationError() }
      return result
    } catch {
      guard (try? sidebarBundle(context)) === bundle else { throw CancellationError() }
      throw error
    }
  }

  private func performSidebarFileAction(_ context: GitFocusedRepoContext,
    path: String, action: GitSidebarFileAction) -> String? {
    guard allowsViewerFiles || action.isPathCopy
      || (action == .openPreview && openSidebarFilePreview != nil)
    else {
      return "This file action is unavailable in a remote workspace."
    }
    guard (try? sidebarBundle(context)) != nil,
      let relativePath = RepositoryRelativePath(rawValue: path)
    else { return sidebarRefusal(context, next: "Retry from the current file list.") }
    let fullPath = (context.repoRoot == "/" ? "" : context.repoRoot) + "/" + relativePath.rawValue
    if action == .openPreview {
      guard let openSidebarFilePreview else { return "File preview is unavailable." }
      return openSidebarFilePreview(context, fullPath)
    }
    let external = FileTreeExternalActions()
    let result: FileTreeActionResult
    switch action {
    case .copyPath: result = external.copy(fullPath, actionID: "file_tree.copy_path")
    case .copyRelativePath: result = external.copy(path, actionID: "file_tree.copy_relative_path")
    case .revealInFinder, .openExternally:
      guard context.repositoryID.endpoint == .local,
        let location = try? LocalFileLocation(path: fullPath, rootPath: context.repoRoot),
        LocalFilePreviewPathValidator().resolvedPathIsContained(location)
      else { return "This file is outside the local repository." }
      result = action == .revealInFinder
        ? external.reveal(fullPath, actionID: "file_tree.reveal_in_finder")
        : external.open(fullPath, actionID: "file_tree.open_externally")
    case .openPreview: return nil
    }
    switch result {
    case .succeeded: return nil
    case .unavailable(let error): return error.reason
    case .failed(let error): return error.message
    }
  }

  /// Why `sidebarBundle` refused. It also refuses while the repository's pane or server is down.
  func sidebarRefusal(_ context: GitFocusedRepoContext, next: String) -> String {
    let isCurrent = model(for: context.workspaceTabID)?.executionBundle
      .map { executionRuntime?.isCurrent($0) != false }
    if context.repositoryID.endpoint != .local, isCurrent != true {
      return GitFocusedRepoPanelState.remoteSessionLostDetail
    }
    if isCurrent == false {
      return "Can't reach this repository's server. Try again once it is connected."
    }
    return "The repository changed. \(next)"
  }

  func sidebarBundle(_ context: GitFocusedRepoContext) throws -> GitRepositoryServiceBundle {
    guard let model = model(for: context.workspaceTabID), !model.isClosed, !model.isRetargeting,
      let current = model.state.resolvedContext,
      current.repositoryID == context.repositoryID,
      !current.belongsToSourcePane || current.sourcePaneContentID == context.sourcePaneContentID,
      current.contextGeneration == context.contextGeneration,
      let bundle = model.executionBundle, bundle.repositoryID == context.repositoryID,
      executionRuntime?.isCurrent(bundle) != false
    else { throw CancellationError() }
    return bundle
  }

  private func sidebarRequest(_ context: GitFocusedRepoContext) -> GitWorkingTreeDiffRequest {
    GitWorkingTreeDiffRequest(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      paneContentID: context.sourcePaneContentID, requestID: GitRequestID(UUID().uuidString),
      documentID: "git-sidebar", generation: context.contextGeneration,
      workingTree: context.snapshot?.workingTree ?? GitWorkingTreeSnapshot(),
      statusIdentity: GitWorkingTreeStatusIdentity(context.requestID.rawValue))
  }
}
