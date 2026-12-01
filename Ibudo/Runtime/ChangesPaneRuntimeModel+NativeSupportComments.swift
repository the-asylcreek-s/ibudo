import Foundation
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime

extension ChangesPaneRuntimeModel {
  func nativeCommentSession(_ identity: DiffRendererIdentity, file: DiffFile,
    contextLines: Int) -> GitSidebarCommentSession? {
    guard ownsNativeIdentity(identity),
      [.ready, .pending, .refreshing].contains(presentationState),
      commentDependencies.commentSourceIsCurrent(), let capturedOwner = commentOwner(),
      let document = lastSafeDocument,
      let baseFile = document.files.first(where: { $0.fileID == file.fileID }),
      file.fallback == nil, file.hunks != nil,
      capturedRepositoryID.endpoint == .local || commentDependencies.commentTarget() != nil else { return nil }
    let sourceDocument = DiffDocument(documentID: document.documentID, sourceKey: document.sourceKey,
      generation: document.generation, files: [file], summary: document.summary,
      renderPolicy: document.renderPolicy, capabilities: document.capabilities)
    let commentContext = ChangesPaneContext(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      sourceWorkspaceID: context.sourceWorkspaceID, sourceWorkspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID, openedFromPanelMode: context.openedFromPanelMode,
      selectedFile: file.displayPath, diffMode: context.diffMode, displayMode: context.displayMode,
      capturedSource: context.capturedSource)
    let source = GitSidebarCommentSource(context: commentContext,
      document: sourceDocument, remoteTarget: commentDependencies.commentTarget(), contextLines: contextLines)
    return GitSidebarCommentSession(source: source, canMutate: true, canEdit: capturedOwner.shared == nil) { [weak self] mutation in
      guard let self, self.ownsNativeIdentity(identity), [.ready, .pending, .refreshing].contains(self.presentationState),
        self.commentDependencies.commentSourceIsCurrent(),
        self.lastSafeDocument?.sourceKey == document.sourceKey,
        self.lastSafeDocument?.files.first(where: { $0.fileID == file.fileID }) == baseFile,
        self.commentDependencies.commentTarget() == source.remoteTarget,
        let owner = self.commentOwner(), owner.store === capturedOwner.store,
        owner.tabID == capturedOwner.tabID else { return .stalePreview }
      let result: FilePreviewSourceCommentMutationResult
      switch mutation {
      case .add(let anchor, let text):
        guard let comment = source.comment(anchor: anchor, text: text) else { return .invalidComment }
        result = await owner.add(comment)
      case .update(let id, let text):
        guard owner.shared == nil else { return .stalePreview }
        guard let comment = owner.comments.first(where: { $0.id == id && source.project($0) != nil }) else {
          return .commentNotFound
        }
        guard (try? comment.updatingCommentText(text)) != nil else { return .invalidComment }
        result = owner.store.updateComposerSourceComment(id, commentText: text, for: owner.tabID)
          == .updated(owner.tabID) ? .updated : .commentNotFound
      case .remove(let id):
        guard owner.comments.contains(where: { $0.id == id && source.project($0) != nil }) else { return .commentNotFound }
        result = await owner.remove(id)
      }
      if result == .updated, owner.shared == nil { owner.didMutate(); self.synchronizeCurrentPresentation() }
      return result
    }
  }
}
