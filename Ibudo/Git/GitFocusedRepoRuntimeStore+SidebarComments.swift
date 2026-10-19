import IbudoAppShell
import IbudoCore

extension GitFocusedRepoRuntimeStore {
  func sidebarCommentSession(_ context: GitFocusedRepoContext, file: DiffFile, contextLines: Int = 3) -> GitSidebarCommentSession? {
    guard let bundle = try? sidebarBundle(context), sidebarCommentOwner?(context) != nil,
      file.fallback == nil, file.hunks != nil,
      context.repositoryID.endpoint == .local || bundle.receipt?.terminalTarget != nil
    else { return nil }
    let source = GitSidebarCommentSource(context: context, file: file, remoteTarget: bundle.receipt?.terminalTarget, contextLines: contextLines)
    return GitSidebarCommentSession(source: source) { [weak self] mutation in
      guard let self else { return .stalePreview }
      let operation: GitSidebarDiagnostic.Operation = switch mutation {
      case .add: .commentAdd
      case .update: .commentUpdate
      case .remove: .commentRemove
      }
      var diagnostic = GitSidebarDiagnostic(operation, mode: file.lane ?? .unstaged, path: file.displayPath)
      diagnostic.outcome = .failed
      diagnostic.needsAttention = true
      diagnostic.reason = "git_sidebar_comment_rejected"
      defer { self.recordSidebarDiagnostic(context, diagnostic) }
      guard (try? self.sidebarBundle(context)) === bundle,
        let owner = self.sidebarCommentOwner?(context)
      else {
        diagnostic.outcome = .stale
        diagnostic.needsAttention = false
        diagnostic.reason = "git_sidebar_comment_stale"
        return .stalePreview
      }
      let updated: Bool
      switch mutation {
      case .add(let anchor, let text):
        guard let comment = source.comment(anchor: anchor, text: text) else { return .invalidComment }
        updated = owner.store.addComposerSourceComment(comment, for: owner.tabID) == .updated(owner.tabID)
      case .update(let id, let text):
        guard let comment = owner.comments.first(where: { $0.id == id && source.project($0) != nil })
        else { return .commentNotFound }
        guard (try? comment.updatingCommentText(text)) != nil else { return .invalidComment }
        updated = owner.store.updateComposerSourceComment(id, commentText: text, for: owner.tabID) == .updated(owner.tabID)
      case .remove(let id):
        guard owner.comments.contains(where: { $0.id == id && source.project($0) != nil })
        else { return .commentNotFound }
        updated = owner.store.removeComposerSourceComment(id, for: owner.tabID) == .updated(owner.tabID)
      }
      if updated {
        owner.didMutate()
        diagnostic.outcome = .succeeded
        diagnostic.reason = nil
      }
      return updated ? .updated : .commentNotFound
    }
  }
}
