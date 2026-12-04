import AppKit
import IbudoAppShell
import IbudoServices
import Foundation
import IbudoCore
import IbudoPaneRuntime

extension SharedComposerComments {
  func updateResult(_ id: ComposerSourceCommentID, text: String, tabID: WorkspaceTabID) async
    -> FilePreviewSourceCommentMutationResult
  {
    do {
      // Store the same trimmed text a local edit or an add would.
      try await update(
        id: id, commentText: text.trimmingCharacters(in: .whitespacesAndNewlines), tabID: tabID)
      return .updated
    } catch ServerServiceError.remote(code: "not_found", message: _) {
      return .commentNotFound
    } catch ServerServiceError.remote(code: "invalid_request", message: _) {
      return .invalidComment
    } catch { return .failed }
  }
}

@MainActor
struct DiffPaneCommentOwner {
  let store: WorkspaceTabStore
  let tabID: WorkspaceTabID
  var shared: SharedComposerComments? = nil
  var didMutate: () -> Void = {}

  var comments: [ComposerSourceComment] {
    store.tabs.first(where: { $0.id == tabID })?.composerState.composerDraft.sourceComments ?? []
  }

  func add(_ comment: ComposerSourceComment) async -> FilePreviewSourceCommentMutationResult {
    if let shared {
      do {
        try await shared.add(comment, tabID: tabID)
        return .updated
      } catch { return .failed }
    }
    return store.addComposerSourceComment(comment, for: tabID) == .updated(tabID)
      ? .updated : .stalePreview
  }

  func update(_ id: ComposerSourceCommentID, text: String) async
    -> FilePreviewSourceCommentMutationResult
  {
    if let shared { return await shared.updateResult(id, text: text, tabID: tabID) }
    return store.updateComposerSourceComment(id, commentText: text, for: tabID) == .updated(tabID)
      ? .updated : .commentNotFound
  }

  func remove(_ id: ComposerSourceCommentID) async -> FilePreviewSourceCommentMutationResult {
    if let shared {
      do {
        try await shared.remove(ids: [id], tabID: tabID)
        return .updated
      } catch { return .failed }
    }
    return store.removeComposerSourceComment(id, for: tabID) == .updated(tabID)
      ? .updated : .commentNotFound
  }
}

extension DiffPaneRuntimeModel {
  var commentDependencies: DiffPaneRuntimeDependencies {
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
    guard let captured = comment.diffProvenance?.diffContext,
      captured.repositoryID == context.repositoryID,
      captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
      let path = captured.selectedFile
    else { return }
    if lastSafeDocument != nil {
      guard commentDependencies.commentSourceIsCurrent(),
        comment.matchesLiveRemoteTarget(commentDependencies.commentTarget())
      else { return }
    }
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
      let captured = comment.diffProvenance?.diffContext,
      captured.capturedSource.acquisitionIdentity == context.capturedSource.acquisitionIdentity,
      let path = captured.selectedFile, context.selectedFile == path,
      let file = document.files.first(where: {
        $0.displayPath == path && (comment.diffProvenance?.lane == nil || $0.lane == comment.diffProvenance?.lane)
      }), file.loadState == nil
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
            lane: file.lane, diffContext: context.replacingSelectedFile(file.displayPath)),
          remoteTarget: commentDependencies.commentTarget())
      else { return false }
      if owner.shared != nil {
        return enqueueSharedCommentMutation(intent.mutationID, identity: identity, owner: owner) {
          await owner.add(comment)
        }
      }
      if let existing = owner.comments.first(where: { $0.id == comment.id }) {
        return existing == comment
      }
      return owner.store.addComposerSourceComment(comment, for: owner.tabID)
        == .updated(owner.tabID)
    }
  }

  func updateComment(_ intent: DiffCommentUpdateIntent, identity: DiffRendererIdentity) -> Bool {
    mutateComment(mutationID: intent.mutationID, identity: identity) { owner, document in
      guard let comment = currentComment(intent.commentID, owner: owner, document: document),
        (try? comment.updatingCommentText(intent.commentText)) != nil
      else { return false }
      if owner.shared != nil {
        return enqueueSharedCommentMutation(intent.mutationID, identity: identity, owner: owner) {
          await owner.update(comment.id, text: intent.commentText)
        }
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
      if owner.shared != nil {
        return enqueueSharedCommentMutation(intent.mutationID, identity: identity, owner: owner) {
          await owner.remove(comment.id)
        }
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
    _ id: String, owner: DiffPaneCommentOwner, document: DiffDocument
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
    mutation: (DiffPaneCommentOwner, DiffDocument) -> Bool?
  ) -> Bool {
    guard ownsPresentation(identity: identity) else { return false }
    if commentDependencies.commentSourceIsCurrent(),
      let result = commentMutationResult, result.mutationID == mutationID {
      synchronizeCurrentPresentation()
      return result.succeeded
    }
    var succeeded = false
    if commentDependencies.commentSourceIsCurrent(), [.ready, .pending, .refreshing].contains(presentationState), let owner = commentOwner(), let document = lastSafeDocument {
      guard let result = mutation(owner, document) else { return true }
      succeeded = result
      if succeeded { owner.didMutate() }
    }
    commentMutationResult = DiffCommentMutationResult(mutationID: mutationID, succeeded: succeeded)
    synchronizeCurrentPresentation()
    return succeeded
  }

  private func enqueueSharedCommentMutation(
    _ mutationID: String, identity: DiffRendererIdentity, owner: DiffPaneCommentOwner,
    operation: @escaping @MainActor () async -> FilePreviewSourceCommentMutationResult
  ) -> Bool? {
    guard pendingSharedCommentMutations.insert(mutationID).inserted else { return nil }
    Task { [weak self] in
      guard let self else { return }
      defer { pendingSharedCommentMutations.remove(mutationID) }
      guard ownsPresentation(identity: identity), commentDependencies.commentSourceIsCurrent(),
        let current = commentOwner(), current.store === owner.store, current.tabID == owner.tabID
      else { return }
      let result = await operation()
      guard ownsPresentation(identity: identity) else { return }
      commentMutationResult = DiffCommentMutationResult(mutationID: mutationID, succeeded: result == .updated)
      synchronizeCurrentPresentation()
    }
    return nil
  }
}
