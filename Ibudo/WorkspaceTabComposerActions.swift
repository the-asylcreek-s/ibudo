import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
@discardableResult
func updateNativeWorkspaceTabComposerDraft(
  _ bodyText: String,
  tabID: WorkspaceTabID,
  store: WorkspaceTabStore?,
  refresh: () -> Void
) -> WorkspaceTabComposerMutationResult {
  guard let store else { return .tabNotFound(tabID) }
  let result = store.updateComposerDraftBody(bodyText, for: tabID)
  if case .updated = result { refresh() }
  return result
}

@MainActor
func updateMainWorkspaceTabComposerDraft(
  _ bodyText: String,
  runtime: IbudoRuntime?,
  refresh: () -> Void
) {
  guard let runtime else { return }
  updateNativeWorkspaceTabComposerDraft(
    bodyText, tabID: runtime.selectedWorkspaceTabStore.selectedTabID,
    store: runtime.selectedWorkspaceTabStore, refresh: refresh)
}

@MainActor
func removeAllNativeWorkspaceTabComposerSourceComments(
  requestedTabID: WorkspaceTabID,
  detachedTabID: WorkspaceTabID,
  store: WorkspaceTabStore?,
  refresh: () -> Void
) {
  guard requestedTabID == detachedTabID,
    let store,
    case .updated = store.removeAllComposerSourceComments(for: detachedTabID)
  else {
    return
  }
  refresh()
}

@MainActor
func removeAllMainWorkspaceTabComposerSourceComments(
  _ tabID: WorkspaceTabID,
  runtime: IbudoRuntime?,
  refresh: () -> Void
) {
  guard let runtime else { return }
  removeAllNativeWorkspaceTabComposerSourceComments(
    requestedTabID: tabID,
    detachedTabID: tabID,
    store: runtime.tabStore(containing: tabID),
    refresh: refresh
  )
}

@MainActor
func removeWorkspaceTabComposerSourceComment(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  refresh: () -> Void
) {
  guard let store = runtime?.tabStore(containing: tabID),
    case .updated = store.removeComposerSourceComment(commentID, for: tabID)
  else { return }
  refresh()
}

@MainActor
@discardableResult
func openWorkspaceTabComposerSourceComment(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  projection: WorkspaceTabActionContextProjection?
) -> ComposerActionUpdateResult {
  guard let runtime,
    let context = projection?.actionContext(tabID: tabID, focusedWindowID: nil)
      ?? runtime.actionContext(tabID: tabID, focusedWindowID: nil),
    context.workspaceTab?.id == tabID,
    let comment = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID })
  else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
  guard runtime.composerCommentSourceIsAvailable(comment, tabID: tabID) else {
    return .unavailable(ComposerCommentActionHandlers.missingSource)
  }
  if comment.diffSide != nil {
    guard let store = runtime.tabStore(containing: tabID) else {
      return .unavailable(ComposerCommentActionHandlers.missingComment)
    }
    let opened = openComposerDiffComment(
      commentID: commentID, tabID: tabID, store: store,
      openPane: { capturedContext in
        runtime.gitRuntimeCoordinator.createOrFocusChangesPane(
          context: capturedContext, in: tabID, tabStore: store)
      },
      reveal: { paneID, comment in
        _ = runtime.focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction)
        runtime.diffRuntimeCoordinator.revealComposerComment(comment, for: paneID)
      })
    projection?.refresh()
    return opened ? .updated : .unavailable(ComposerCommentActionHandlers.missingSource)
  }
  let result: ComposerActionUpdateResult
  if comment.location.remote != nil {
    switch runtime.filePreviewRuntimeStore.openCapturedComment?(comment.location, context) {
    case .succeeded: result = .updated
    case .unavailable, nil: result = .unavailable(ComposerCommentActionHandlers.missingSource)
    case .failed: result = .failed(composerSourceOpenFailure())
    }
  } else {
    var payload: [String: ActionPayload] = ["path": .string(comment.location.path)]
    if let root = comment.location.rootPath { payload["root_path"] = .string(root) }
    let request = ActionRequest(id: "file_preview.open", payload: payload)
    let dispatched = runtime.actionDispatcher.dispatch(request, context: context)
    runtime.postDispatchObserver?(request, dispatched)
    switch dispatched {
    case .succeeded: result = .updated
    case .failed: result = .failed(composerSourceOpenFailure())
    case .unavailable, .requiresConfirmation: result = .unavailable(ComposerCommentActionHandlers.missingSource)
    }
  }
  projection?.refresh()
  return result
}

@MainActor
func recordWorkspaceTabComposerFocusTrace(
  runtime: IbudoRuntime?,
  attributes: [String: RuntimeTraceAttributeValue],
  status: RuntimeTraceStatus
) {
  guard let runtime else { return }
  let span = runtime.runtimeTraceRecorder.startSpan(
    name: "focus.transition.composer_responder",
    category: .diagnostics,
    attributes: attributes
  )
  span.finish(status: status)
}

@MainActor
@discardableResult
func openComposerDiffComment(
  commentID: ComposerSourceCommentID, tabID: WorkspaceTabID, store: WorkspaceTabStore,
  openPane: (ChangesPaneContext) -> WorkspaceTabChangesPaneCreateResult,
  reveal: (PaneContentID, ComposerSourceComment) -> Void
) -> Bool {
  guard
    let comment = store.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID }),
    comment.diffSide != nil, let context = comment.diffProvenance?.changesContext,
    context.repoRoot == comment.location.rootPath,
    context.selectedFile != nil
  else { return false }
  let target = context.replacingRendererRestoreState(ChangesPaneRendererRestoreState())
  switch openPane(target) {
  case .created(let paneID), .focusedExisting(let paneID):
    reveal(paneID, comment)
    return true
  case .invalidContext, .tabNotFound, .layoutRejected:
    return false
  }
}

@MainActor
extension IbudoRuntime {
  func composerCommentSourceIsAvailable(_ comment: ComposerSourceComment, tabID: WorkspaceTabID) -> Bool {
    guard let remote = comment.location.remote else { return true }
    guard let target = comment.remoteTarget,
      let tab = tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID }),
      tab.paneContents.contains(where: { $0.id == remote.sourcePaneContentID && $0.kind == .sshTerminal })
    else { return false }
    if comment.diffSide != nil {
      return gitRuntimeCoordinator.gitFocusedRepoRuntimeStore.executionRuntime?.commentBundle(for: comment) != nil
    }
    return filePreviewRuntimeStore.remoteRuntime?.commentTarget(for: remote) == target
  }
}

private func composerSourceOpenFailure() -> ActionDispatchFailure {
  ActionDispatchFailure(
    message: "Comment source could not be opened.",
    diagnostic: ActionDispatchDiagnostic(
      actionID: "composer.comment.open", domain: .system, severity: .error, recovery: .retryable,
      message: "Comment source could not be opened.", diagnosticCode: "composer_comment_open_failed"))
}
