import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension DiffPaneRuntimeModel {
  func nativeSupport(identity: DiffRendererIdentity,
    conflictStore: GitFocusedRepoRuntimeStore? = nil, allowsOwnerFilePreview: Bool = false,
    openPreview: @escaping @MainActor (DiffPaneContext, PaneContentID, String) -> String?) -> NativeDiffPaneSupport? {
    guard ownsNativeIdentity(identity), !isApplyingAutomaticRefresh,
      presentationState == .ready || presentationState == .pending || presentationState == .clean || presentationState == .refreshing,
      lastSafeDocument != nil else { return nil }
    // Rendering can precede acceptance. Providers must read the accepted snapshot,
    // rather than the previous status under the next renderer identity.
    if isWorkingTreeSource, baseSnapshot?.requestID.rawValue != identity.requestID { return nil }
    let focused = GitFocusedRepoContext(
      workspaceID: context.sourceWorkspaceID, workspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: paneContentID, sourcePaneTitle: "Diff", sourcePaneIndex: 0,
      localCWD: capturedRepoRoot, cwdSource: .requested, repositoryID: capturedRepositoryID,
      repoRoot: capturedRepoRoot, snapshot: statusSnapshot, resolvedAt: statusSnapshot?.cacheFreshness?.updatedAt ?? .distantPast,
      requestID: GitRequestID(identity.requestID), contextGeneration: identity.generation)
    var provider = GitSidebarDiffProvider(
      statistics: { [weak self] captured in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { throw CancellationError() }
        if !self.isWorkingTreeSource {
          guard self.ownsPresentation(identity: identity) else { throw CancellationError() }
          return Dictionary((self.lastSafeDocument?.files ?? []).map { ($0.displayPath, $0.stats) }, uniquingKeysWith: { first, _ in first })
        }
        let bundle = try await self.nativeBundle(identity)
        let result = try await bundle.workingTreeDiff.acquireSidebarStatistics(self.nativeRequest(identity))
        try self.validateNativeBundle(bundle, identity: identity)
        return result
      },
      file: { [weak self] captured, path, lane in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { throw CancellationError() }
        return try await self.nativeFile(identity, path: path, lane: lane, contextLines: 3)
      },
      performFileAction: { [weak self] captured, path, action in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { return "The file selection changed. Refresh and try again." }
        return self.nativeFileAction(
          identity, path: path, action: action, allowsOwnerFilePreview: allowsOwnerFilePreview,
          openPreview: openPreview)
      })
    provider.allowsViewerFiles = dependencies.allowsViewerFiles
    provider.diagnose = { [weak conflictStore] context, event in conflictStore?.recordSidebarDiagnostic(context, event) }
    provider.allowsOwnerFilePreview = allowsOwnerFilePreview
    if isWorkingTreeSource {
      if let conflictStore { configureNativeConflicts(&provider, identity: identity, store: conflictStore) }
      provider.contextFile = { [weak self] captured, path, lane, count in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { throw CancellationError() }
        return try await self.nativeFile(identity, path: path, lane: lane, contextLines: count)
      }
      provider.applyHunk = { [weak self] captured, file, hunk, line in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { return "The hunk selection changed. Refresh and try again." }
        return self.startNativeMutation(.hunk(file, hunk, anchorLine: line), identity: identity)
      }
      let confirmationFiles = lastSafeDocument?.files ?? []
      provider.revert = { [weak self] captured, files in
        guard let self, captured.requestID.rawValue == identity.requestID,
          captured.repositoryID == self.capturedRepositoryID, captured.sourcePaneContentID == self.paneContentID,
          self.isWorkingTreeSource,
          let current = try? self.currentNativeActionIdentity() else { return "The selection changed. Open Revert again from the current file list." }
        if current.requestID != identity.requestID {
          // Every lane of the path must be loaded and unchanged; revert rewrites the unstaged side.
          guard files.allSatisfy({ selected in
            let previous = confirmationFiles.filter { $0.displayPath == selected.path }
            let latest = self.lastSafeDocument?.files.filter { $0.displayPath == selected.path } ?? []
            return !previous.isEmpty && previous.allSatisfy { $0.loadState == nil } && previous == latest
          }) else { return "The selected files changed. Open Revert again from the current file list." }
        }
        return self.startNativeMutation(.revert(files), identity: current)
      }
    } else {
      provider.contextFile = { [weak self] captured, path, _, count in
        guard let self, self.matchesNativeContext(captured, identity: identity) else { throw CancellationError() }
        return try await self.nativeCapturedContextFile(identity, path: path, contextLines: count)
      }
    }
    // A refresh can keep the generation, but it ends reads that belong to the previous request.
    provider.images = GitImagePreviewSource(
      scope: lastSafeDocument?.sourceKey ?? "", revision: identity.requestID, contentChanges: contentChanges,
      cache: conflictStore?.imagePreviews ?? GitImagePreviewCache()
    ) { [weak self] captured, file, known in
      guard let self, self.matchesNativeContext(captured, identity: identity) else { throw CancellationError() }
      return try await self.nativeImage(identity, file: file, known: known)
    }
    provider.syntaxHighlight = { source, language in
      try await NativeSyntaxHighlighter.shared.highlight(source, language: language)
    }
    provider.commentSession = { [weak self] captured, file, lines in
      guard let self, self.matchesNativeContext(captured, identity: identity) else { return nil }
      return self.nativeCommentSession(identity, file: file, contextLines: lines)
    }
    return NativeDiffPaneSupport(context: focused, provider: provider,
      sourceComments: commentOwner()?.comments ?? [], canMutate: canMutateNative(identity),
      pendingFilePaths: Set(pendingFileOperations.values.filter {
        $0.family != .resolve && !nativeBulkOperationIDs.contains($0.operationID)
      }.flatMap { $0.paths.map(\.rawValue) }), isBulkOperationPending: !nativeBulkOperationIDs.isEmpty,
      reviewFile: { [weak self] path in
        guard let self else { throw CancellationError() }
        guard self.isWorkingTreeSource else {
          return [try await self.nativeFile(identity, path: path, lane: .unstaged, contextLines: 3)]
        }
        let acquired = try await self.nativeFiles(identity, path: path)
        guard self.ownsNativeIdentity(identity) else { throw CancellationError() }
        let placeholders = self.baseSnapshot?.document.files.filter { $0.displayPath == path.rawValue } ?? []
        guard !placeholders.isEmpty, placeholders.map(\.lane) == acquired.map(\.lane) else { throw CancellationError() }
        let files = self.loadedLaneFiles(acquired, retaining: placeholders)
        for file in files { self.replaceFile(fileID: file.fileID, with: file, render: false) }
        self.synchronizeCurrentPresentation()
        await self.pendingProjectionTask?.value
        guard self.ownsNativeIdentity(identity) else { throw CancellationError() }
        return files
      },
      stageOrUnstageAll: { [weak self] in
        guard let self else { return "The Diff pane is unavailable." }
        // Stage all while anything is unstaged or untracked; otherwise unstage everything.
        let stagesAll = self.statusSnapshot?.workingTree.hasUnstagedChanges ?? true
        return self.startNativeMutation(.all(stagesAll ? .unstaged : .staged), identity: identity)
      })
  }

  func matchesNativeContext(_ captured: GitFocusedRepoContext, identity: DiffRendererIdentity) -> Bool {
    ownsNativeIdentity(identity)
      && captured.repositoryID == capturedRepositoryID
      && captured.sourcePaneContentID == paneContentID
      && captured.requestID.rawValue == identity.requestID
      && captured.contextGeneration == identity.generation
  }

  func ownsNativeIdentity(_ identity: DiffRendererIdentity) -> Bool {
    ownsPresentation(identity: identity)
      && (!isWorkingTreeSource || (requestID?.rawValue == identity.requestID && generation == identity.generation))
  }

  func currentNativeActionIdentity() throws -> DiffRendererIdentity {
    guard !isClosed, let document = lastSafeDocument, let presentedRequestID,
      presentedRequestID == requestID, baseSnapshot?.requestID == requestID,
      commentDependencies.commentSourceIsCurrent() else { throw CancellationError() }
    return DiffRendererIdentity(requestID: presentedRequestID.rawValue, paneID: paneContentID.rawValue,
      documentID: document.documentID, generation: generation)
  }

  func canMutateNative(_ identity: DiffRendererIdentity) -> Bool {
    ownsNativeIdentity(identity) && isWorkingTreeSource && !nativeExecutionInvalidated
      && (presentationState == .ready || presentationState == .pending)
      && !isApplyingAutomaticRefresh && dependencies.resolveNativeExecution != nil
      && commentDependencies.commentSourceIsCurrent()
  }

  func nativeMutationBundle() async throws -> GitRepositoryServiceBundle {
    guard !isClosed, let resolve = dependencies.resolveNativeExecution,
      let bundle = await resolve() else { throw CancellationError() }
    try validateNativeMutationBundle(bundle)
    return bundle
  }

  func validateNativeMutationBundle(_ bundle: GitRepositoryServiceBundle) throws {
    guard !isClosed, !nativeExecutionInvalidated, commentDependencies.commentSourceIsCurrent(),
      dependencies.executionIsCurrent(bundle), bundle.repositoryID == capturedRepositoryID
    else { throw CancellationError() }
  }

  func nativeBundle(_ identity: DiffRendererIdentity) async throws -> GitRepositoryServiceBundle {
    guard ownsNativeIdentity(identity), let resolve = dependencies.resolveNativeExecution,
      let bundle = await resolve() else { throw CancellationError() }
    try validateNativeBundle(bundle, identity: identity)
    return bundle
  }

  func validateNativeBundle(_ bundle: GitRepositoryServiceBundle, identity: DiffRendererIdentity) throws {
    guard ownsNativeIdentity(identity), dependencies.executionIsCurrent(bundle),
      bundle.repositoryID == capturedRepositoryID else { throw CancellationError() }
  }

  func nativeRequest(_ identity: DiffRendererIdentity) -> GitWorkingTreeDiffRequest {
    GitWorkingTreeDiffRequest(repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
      paneContentID: paneContentID, requestID: GitRequestID(identity.requestID),
      documentID: identity.documentID, generation: identity.generation,
      workingTree: statusSnapshot?.workingTree ?? GitWorkingTreeSnapshot(),
      statusIdentity: GitWorkingTreeStatusIdentity(identity.requestID))
  }

  private func nativeFile(_ identity: DiffRendererIdentity, path: RepositoryRelativePath,
    lane: DiffLaneIdentity, contextLines: Int) async throws -> DiffFile {
    guard ownsPresentation(identity: identity) else { throw CancellationError() }
    if !isWorkingTreeSource {
      guard let file = lastSafeDocument?.files.first(where: { $0.displayPath == path.rawValue }) else {
        throw CancellationError()
      }
      return file
    }
    let bundle = try await nativeBundle(identity)
    var request = nativeRequest(identity)
    request.contextLines = contextLines
    let result = try await bundle.workingTreeDiff.acquireFile(request, path: path, lane: lane)
    try validateNativeBundle(bundle, identity: identity)
    return result
  }

  private func nativeImage(_ identity: DiffRendererIdentity, file: DiffFile,
    known: GitImageVersion?) async throws -> GitImagePreviewRead {
    let bundle = try await nativeBundle(identity)
    do {
      let result: GitImagePreviewRead
      if isWorkingTreeSource {
        guard let path = RepositoryRelativePath(rawValue: file.displayPath) else { throw CancellationError() }
        result = try await bundle.imagePreview.read(
          nativeRequest(identity), path: path, lane: file.lane ?? .unstaged, known: known)
      } else {
        result = try await bundle.imagePreview.readCaptured(
          file, includesWorkingTree: branchResolution?.includesWorkingTree == true,
          repositoryID: capturedRepositoryID, requestID: GitRequestID(identity.requestID), known: known)
      }
      try validateNativeBundle(bundle, identity: identity)
      return result
    } catch {
      // A read that failed because the pane moved on is cancelled, so the view keeps its image.
      try validateNativeBundle(bundle, identity: identity)
      throw error
    }
  }

  /// Reads one file of a commit, stash or branch source again with `contextLines` of context.
  private func nativeCapturedContextFile(_ identity: DiffRendererIdentity, path: RepositoryRelativePath,
    contextLines: Int) async throws -> DiffFile {
    guard ownsPresentation(identity: identity), let source = capturedDiffSource,
      let visible = lastSafeDocument?.files.first(where: { $0.displayPath == path.rawValue })
    else { throw CancellationError() }
    let bundle = try await nativeBundle(identity)
    let snapshot = try await bundle.capturedDiff.acquire(GitCapturedDiffRequest(
      repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID, requestID: GitRequestID(UUID().uuidString),
      documentID: identity.documentID, generation: identity.generation, source: source, path: path,
      oldPath: visible.oldDisplayPath.flatMap(RepositoryRelativePath.init(rawValue:)), contextLines: contextLines))
    try validateNativeBundle(bundle, identity: identity)
    return try snapshot.contextFile(for: visible)
  }

  private func nativeFiles(_ identity: DiffRendererIdentity, path: RepositoryRelativePath) async throws -> [DiffFile] {
    guard ownsPresentation(identity: identity) else { throw CancellationError() }
    let bundle = try await nativeBundle(identity)
    let result = try await bundle.workingTreeDiff.acquireFiles(nativeRequest(identity), path: path)
    try validateNativeBundle(bundle, identity: identity)
    return result
  }

  private func nativeFileAction(_ identity: DiffRendererIdentity, path: String,
    action: GitSidebarFileAction, allowsOwnerFilePreview: Bool,
    openPreview: @MainActor (DiffPaneContext, PaneContentID, String) -> String?) -> String? {
    guard dependencies.allowsViewerFiles || action.isPathCopy
      || (action == .openPreview && allowsOwnerFilePreview)
    else {
      return "This file action is unavailable in a remote workspace."
    }
    guard ownsPresentation(identity: identity), commentDependencies.commentSourceIsCurrent(),
      lastSafeDocument?.files.contains(where: { $0.displayPath == path }) == true,
      let path = RepositoryRelativePath(rawValue: path) else { return "The file changed. Refresh the Diff pane." }
    let fullPath = (capturedRepoRoot == "/" ? "" : capturedRepoRoot) + "/" + path.rawValue
    if action == .openPreview {
      let sourcePaneID: PaneContentID
      switch capturedRepositoryID.endpoint {
      case .local: sourcePaneID = context.sourcePaneContentID
      case .ssh:
        guard let target = commentDependencies.commentTarget(), target.locality == .remote else {
          return "The remote repository connection is unavailable. Refresh and try again."
        }
        sourcePaneID = target.paneContentID
      }
      return openPreview(context, sourcePaneID, fullPath)
    }
    let external = FileTreeExternalActions()
    let result: FileTreeActionResult
    switch action {
    case .copyPath: result = external.copy(fullPath, actionID: "file_tree.copy_path")
    case .copyRelativePath: result = external.copy(path.rawValue, actionID: "file_tree.copy_relative_path")
    case .revealInFinder, .openExternally:
      guard capturedRepositoryID.endpoint == .local,
        let location = try? LocalFileLocation(path: fullPath, rootPath: capturedRepoRoot),
        LocalFilePreviewPathValidator().resolvedPathIsContained(location) else {
        return "This file is outside the local repository."
      }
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
}
