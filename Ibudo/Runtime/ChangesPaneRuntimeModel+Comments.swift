import AppKit
import Foundation
import IbudoCore
import IbudoPaneRuntime

@MainActor
struct ChangesPaneCommentOwner {
  let store: WorkspaceTabStore
  let tabID: WorkspaceTabID
  var didMutate: () -> Void = {}

  var comments: [ComposerSourceComment] {
    store.tabs.first(where: { $0.id == tabID })?.composerState.composerDraft.sourceComments ?? []
  }
}

extension ChangesPaneRuntimeModel {
  var commentDependencies: ChangesPaneRuntimeDependencies {
    commentDocumentDependencies ?? dependencies
  }

  func reconcileCommentSourceAvailability() {
    guard !isClosed, capturedRepositoryID.endpoint != .local, lastSafeDocument != nil else { return }
    let isCurrent = commentDependencies.commentSourceIsCurrent()
    guard projectedCommentSourceIsCurrent != isCurrent else { return }
    projectedCommentSourceIsCurrent = isCurrent
    if !isCurrent { isCommentEditorFocused = false }
    synchronizeCurrentPresentation()
  }

  func revealComposerComment(_ comment: ComposerSourceComment) {
    guard let captured = comment.diffProvenance?.changesContext,
      captured.repositoryID == context.repositoryID,
      comment.remoteTarget == commentDependencies.commentTarget(), commentDependencies.commentSourceIsCurrent(),
      captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
      let path = captured.selectedFile
    else { return }
    activateFile(path, commentID: comment.id)
    if (comment.diffProvenance?.contextLines ?? 3) > 3, let relativePath = RepositoryRelativePath(rawValue: path) {
      _ = requestFileDiff(relativePath, revealContext: true)
    }
  }

  func restorePendingCommentReveal() async {
    guard !isClosed, !isApplyingAutomaticRefresh, commentRevealActivationCompleted, commentDependencies.commentSourceIsCurrent(),
      let id = pendingCommentReveal, presentationState == .ready,
      let comment = commentOwner()?.comments.first(where: { $0.id == id }),
      let document = lastSafeDocument,
      let captured = comment.diffProvenance?.changesContext,
      captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
      let path = captured.selectedFile, context.selectedFile == path,
      let file = document.files.first(where: { $0.displayPath == path }), file.loadState == nil
    else { return }
    guard
      let hints = ComposerDiffCommentProjection.restoreHints(
        for: comment, in: document, repoRoot: capturedRepoRoot,
        repositoryID: capturedRepositoryID, remoteTarget: commentDependencies.commentTarget())
    else { return }
    pendingCommentReveal = nil
    try? await handle.restore(hints)
  }

  func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool {
    guard !isClosed else { return false }
    if handle.ownsCommentEditorKeyEquivalent(event) { return true }
    guard isCommentEditorFocused,
      let responder = event.window?.firstResponder as? NSView, let host = handle.hostView
    else { return false }
    return responder === host || responder.isDescendant(of: host)
  }

  func createComment(_ intent: DiffCommentChipIntent, identity: DiffRendererIdentity) -> Bool {
    mutateComment(mutationID: intent.mutationID, identity: identity) { owner, document in
      guard
        let selection = ComposerDiffSelection.resolve(
          intent.range, in: document, repoRoot: capturedRepoRoot,
        repositoryID: capturedRepositoryID, remoteTarget: commentDependencies.commentTarget()),
        let file = document.files.first(where: { $0.fileID == intent.range.start.fileID }),
        let comment = try? ComposerSourceComment(
          id: ComposerSourceCommentID(intent.commentID), location: selection.location,
          lineRange: selection.lineRange, selectedText: selection.selectedText,
          commentText: intent.commentText, diffSide: selection.side,
          diffProvenance: ComposerDiffProvenance(
            sourceKey: document.sourceKey, anchor: intent.range,
            selectedTextDigest: selection.selectedTextDigest,
            lane: file.lane, changesContext: context.replacingSelectedFile(file.displayPath)),
          remoteTarget: commentDependencies.commentTarget())
      else { return false }
      if let existing = owner.comments.first(where: { $0.id == comment.id }) {
        return existing == comment
      }
      return owner.store.addComposerSourceComment(comment, for: owner.tabID)
        == .updated(owner.tabID)
    }
  }

  func updateComment(_ intent: DiffCommentUpdateIntent, identity: DiffRendererIdentity) -> Bool {
    mutateComment(mutationID: intent.mutationID, identity: identity) { owner, document in
      guard let comment = currentComment(intent.commentID, owner: owner, document: document) else {
        return false
      }
      return owner.store.updateComposerSourceComment(
        comment.id, commentText: intent.commentText, for: owner.tabID)
        == .updated(owner.tabID)
    }
  }

  func removeComment(_ intent: DiffCommentRemoveIntent, identity: DiffRendererIdentity) -> Bool {
    mutateComment(mutationID: intent.mutationID, identity: identity) { owner, document in
      guard let comment = currentComment(intent.commentID, owner: owner, document: document) else {
        return false
      }
      return owner.store.removeComposerSourceComment(comment.id, for: owner.tabID)
        == .updated(owner.tabID)
    }
  }

  func projectedComments(in document: DiffDocument) -> [DiffCommentProjection] {
    guard commentDependencies.commentSourceIsCurrent(), let owner = commentOwner() else { return [] }
    return owner.comments.compactMap {
      ComposerDiffCommentProjection.project($0, in: document, repoRoot: capturedRepoRoot,
        repositoryID: capturedRepositoryID, remoteTarget: commentDependencies.commentTarget())
    }
  }

  private func currentComment(
    _ id: String, owner: ChangesPaneCommentOwner, document: DiffDocument
  ) -> ComposerSourceComment? {
    guard let comment = owner.comments.first(where: { $0.id.rawValue == id }),
      ComposerDiffCommentProjection.project(comment, in: document, repoRoot: capturedRepoRoot,
        repositoryID: capturedRepositoryID, remoteTarget: commentDependencies.commentTarget())
        != nil
    else { return nil }
    return comment
  }

  private func mutateComment(
    mutationID: String, identity: DiffRendererIdentity,
    mutation: (ChangesPaneCommentOwner, DiffDocument) -> Bool
  ) -> Bool {
    guard ownsPresentation(identity: identity) else { return false }
    if commentDependencies.commentSourceIsCurrent(),
      let result = commentMutationResult, result.mutationID == mutationID {
      synchronizeCurrentPresentation()
      return result.succeeded
    }
    var succeeded = false
    if commentDependencies.commentSourceIsCurrent(), [.ready, .pending, .refreshing].contains(presentationState), let owner = commentOwner(), let document = lastSafeDocument {
      succeeded = mutation(owner, document)
      if succeeded { owner.didMutate() }
    }
    commentMutationResult = DiffCommentMutationResult(mutationID: mutationID, succeeded: succeeded)
    synchronizeCurrentPresentation()
    return succeeded
  }
}
