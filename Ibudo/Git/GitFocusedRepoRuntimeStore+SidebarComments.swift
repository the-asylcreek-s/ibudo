import IbudoAppShell
import IbudoCore

extension GitFocusedRepoRuntimeStore {
  func sidebarCommentSession(_ context: GitFocusedRepoContext, file: DiffFile, contextLines: Int = 3,
    captured: (source: CapturedDiffSource, sourceKey: String)? = nil) -> GitSidebarCommentSession? {
    guard let bundle = try? sidebarBundle(context), let capturedOwner = sidebarCommentOwner?(context),
      file.fallback == nil, file.hunks != nil,
      context.repositoryID.endpoint == .local || bundle.receipt?.terminalTarget != nil
    else { return nil }
    let source = GitSidebarCommentSource(context: context, file: file, remoteTarget: bundle.receipt?.terminalTarget,
      contextLines: contextLines, source: captured?.source ?? .uncommitted,
      sourceKey: captured?.sourceKey ?? CapturedDiffSource.uncommittedDocumentSourceKey)
    return GitSidebarCommentSession(source: source, canEdit: capturedOwner.shared == nil) { [weak self] mutation in
      guard let self else { return .stalePreview }
      let operation: GitSidebarDiagnostic.Operation = switch mutation {
      case .add: .commentAdd
      case .update: .commentUpdate
      case .remove: .commentRemove
      }
      var diagnostic = GitSidebarDiagnostic(operation, lane: file.lane, path: file.displayPath)
      diagnostic.outcome = .failed
      diagnostic.needsAttention = true
      diagnostic.reason = "git_sidebar_comment_rejected"
      defer { self.recordSidebarDiagnostic(context, diagnostic) }
      guard (try? self.sidebarBundle(context)) === bundle,
        let owner = self.sidebarCommentOwner?(context), owner.store === capturedOwner.store,
        owner.tabID == capturedOwner.tabID
      else {
        diagnostic.outcome = .stale
        diagnostic.needsAttention = false
        diagnostic.reason = "git_sidebar_comment_stale"
        return .stalePreview
      }
      let result: FilePreviewSourceCommentMutationResult
      switch mutation {
      case .add(let anchor, let text):
        guard let comment = source.comment(anchor: anchor, text: text) else { return .invalidComment }
        result = await owner.add(comment)
      case .update(let id, let text):
        guard owner.shared == nil else { return .stalePreview }
        guard let comment = owner.comments.first(where: { $0.id == id && source.project($0) != nil })
        else { return .commentNotFound }
        guard (try? comment.updatingCommentText(text)) != nil else { return .invalidComment }
        result = owner.store.updateComposerSourceComment(id, commentText: text, for: owner.tabID)
          == .updated(owner.tabID) ? .updated : .commentNotFound
      case .remove(let id):
        guard owner.comments.contains(where: { $0.id == id && source.project($0) != nil })
        else { return .commentNotFound }
        result = await owner.remove(id)
      }
      if result == .updated {
        if owner.shared == nil { owner.didMutate() }
        diagnostic.outcome = .succeeded
        diagnostic.reason = nil
      }
      return result
    }
  }
}
