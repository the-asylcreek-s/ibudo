import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
func updateNativeWorkspaceTabComposerDraft(
  _ bodyText: String,
  tabID: WorkspaceTabID,
  store: WorkspaceTabStore?,
  refresh: () -> Void
) {
  guard let store else {
    return
  }
  _ = store.updateComposerDraftBody(bodyText, for: tabID)
  refresh()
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
func openWorkspaceTabComposerSourceComment(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  projection: WorkspaceTabActionContextProjection?
) {
  guard let runtime,
    let context = projection?.actionContext(tabID: tabID, focusedWindowID: nil),
    context.workspaceTab?.id == tabID,
    let comment = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID })
  else { return }
  var payload: [String: ActionPayload] = ["path": .string(comment.location.path)]
  if let root = comment.location.rootPath { payload["root_path"] = .string(root) }
  let request = ActionRequest(id: "file_preview.open", payload: payload)
  let result = runtime.actionDispatcher.dispatch(request, context: context)
  runtime.postDispatchObserver?(request, result)
  projection?.refresh()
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
