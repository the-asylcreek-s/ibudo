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
  if case .updated = runtime?.removeComposerComments(tabID: tabID) { refresh() }
}

@MainActor
func removeWorkspaceTabComposerSourceComment(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  refresh: () -> Void
) {
  if case .updated = runtime?.removeComposerComments(tabID: tabID, commentID: commentID) {
    refresh()
  }
}

/// What is left to do once a comment's source is checked: nothing, or open a preview.
private enum ComposerCommentOpenStep {
  case finished(ComposerActionUpdateResult)
  case file(ActionRequest, ActionContextSnapshot)
  case remote(FilePreviewLocation, ActionContextSnapshot)
}

@MainActor
@discardableResult
func openWorkspaceTabComposerSourceComment(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  projection: WorkspaceTabActionContextProjection?
) -> ComposerActionUpdateResult {
  guard let runtime else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
  let result: ComposerActionUpdateResult
  switch composerCommentOpenStep(
    tabID: tabID, commentID: commentID, runtime: runtime, projection: projection)
  {
  case .finished(let finished): return finished
  case .file(let request, let context):
    result = composerFileOpenResult(
      RemoteServersRuntime.$actionTarget.withValue(.local) {
        let result = runtime.actionDispatcher.dispatch(request, context: context)
        runtime.postDispatchObserver?(request, result)
        return result
      })
  case .remote(let location, let context):
    result = composerRemoteOpenResult(
      runtime.filePreviewRuntimeStore.openCapturedComment?(location, context))
  }
  projection?.refresh()
  return result
}

/// Returns once the preview holds the keyboard, for the palette, which restores focus after.
@MainActor
func openWorkspaceTabComposerSourceCommentAsync(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime?,
  projection: WorkspaceTabActionContextProjection?
) async -> ComposerActionUpdateResult {
  guard let runtime else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
  let result: ComposerActionUpdateResult
  switch composerCommentOpenStep(
    tabID: tabID, commentID: commentID, runtime: runtime, projection: projection)
  {
  case .finished(let finished): return finished
  case .file(let request, let context):
    let dispatched = try? await RemoteServersRuntime.$actionTarget.withValue(.local) {
      try await runtime.actionDispatcher.dispatchAsync(request, context: context)
    }
    if let dispatched { runtime.postDispatchObserver?(request, dispatched) }
    result = composerFileOpenResult(dispatched)
  case .remote(let location, let context):
    result = composerRemoteOpenResult(
      await runtime.filePreviewRuntimeStore.openCapturedCommentAsync?(location, context))
  }
  projection?.refresh()
  return result
}

@MainActor
private func composerCommentOpenStep(
  tabID: WorkspaceTabID,
  commentID: ComposerSourceCommentID,
  runtime: IbudoRuntime,
  projection: WorkspaceTabActionContextProjection?
) -> ComposerCommentOpenStep {
  let actionContext = if let projection {
    projection.actionContext(tabID: tabID, focusedWindowID: nil)
  } else {
    runtime.actionContext(tabID: tabID, focusedWindowID: nil)
  }
  guard let context = actionContext, context.workspaceTab?.id == tabID,
    let comment = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID })
  else { return .finished(.unavailable(ComposerCommentActionHandlers.missingComment)) }
  guard runtime.composerCommentSourceIsAvailable(comment, tabID: tabID) else {
    return .finished(.unavailable(ComposerCommentActionHandlers.missingSource))
  }
  if comment.diffSide != nil {
    guard let store = runtime.tabStore(containing: tabID) else {
      return .finished(.unavailable(ComposerCommentActionHandlers.missingComment))
    }
    guard let target = composerDiffCommentTarget(commentID: commentID, tabID: tabID, store: store)
    else { return .finished(.unavailable(ComposerCommentActionHandlers.missingSource)) }
    let opener = runtime.diffPaneOpener
    let mayFocus = opener.focusGuard(tabID)
    let sourcePaneID = context.selectedPane?.id
    Task { @MainActor in
      await openComposerDiffComment(
        target, tabID: tabID, sourcePaneID: sourcePaneID, opener: opener, mayFocus: mayFocus,
        reveal: { paneID, comment in
          let execution = runtime.gitFocusedRepoRuntimeStore.executionRuntime
          if let bundle = execution?.commentBundle(for: comment) {
            execution?.capture(bundle, paneID: paneID)
          } else if let source = runtime.sshDiffCommentRecoverySource(comment, tabID: tabID) {
            execution?.prepareCommentRecovery(source, paneID: paneID)
          }
          runtime.diffRuntimeCoordinator.revealComposerComment(comment, for: paneID)
        })
    }
    projection?.refresh()
    return .finished(.updated)
  }
  if let file = comment.location.ownerFile ?? comment.location.local {
    return .file(composerFilePreviewOpenRequest(file), context)
  } else if let remote = comment.location.remote {
    guard let target = runtime.liveComposerCommentPreviewTarget(comment, for: remote, tabID: tabID),
      let remoteRuntime = runtime.filePreviewRuntimeStore.remoteRuntime,
      (try? remoteRuntime.bindComment(remote, target: target)) != nil
    else { return .finished(.unavailable(ComposerCommentActionHandlers.missingSource)) }
    return .remote(comment.location.previewLocation, context)
  }
  return .finished(.unavailable(ComposerCommentActionHandlers.missingSource))
}

private func composerFilePreviewOpenRequest(_ file: LocalFileLocation) -> ActionRequest {
  var payload: [String: ActionPayload] = ["path": .string(file.path)]
  if let rootPath = file.rootPath { payload["root_path"] = .string(rootPath) }
  return ActionRequest(id: "file_preview.open", payload: payload)
}

private func composerFileOpenResult(_ result: ActionDispatchResult?) -> ComposerActionUpdateResult {
  switch result {
  case .succeeded: return .updated
  case .failed: return .failed(composerSourceOpenFailure())
  // A refused open keeps its own reason and code.
  case .unavailable(let refused): return .unavailable(refused)
  case .requiresConfirmation, nil: return .unavailable(ComposerCommentActionHandlers.missingSource)
  }
}

private func composerRemoteOpenResult(_ result: FilePreviewActionResult?) -> ComposerActionUpdateResult {
  switch result {
  case .succeeded: return .updated
  case .unavailable(let refused): return .unavailable(refused)
  case nil: return .unavailable(ComposerCommentActionHandlers.missingSource)
  case .failed: return .failed(composerSourceOpenFailure())
  }
}

@MainActor
private func openHostFileComment(
  _ file: LocalFileLocation, dispatch: (ActionRequest) -> ActionDispatchResult
) -> ComposerActionUpdateResult {
  composerFileOpenResult(dispatch(composerFilePreviewOpenRequest(file)))
}

@MainActor
private func openHostFileCommentAsync(
  _ file: LocalFileLocation, dispatch: (ActionRequest) async -> ActionDispatchResult?
) async -> ComposerActionUpdateResult {
  composerFileOpenResult(await dispatch(composerFilePreviewOpenRequest(file)))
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

/// A diff-side comment and the Diff pane context it opens.
struct ComposerDiffCommentTarget {
  let comment: ComposerSourceComment
  let context: DiffPaneContext
}

@MainActor
func composerDiffCommentTarget(
  commentID: ComposerSourceCommentID, tabID: WorkspaceTabID, store: WorkspaceTabStore
) -> ComposerDiffCommentTarget? {
  guard
    let comment = store.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID }),
    comment.diffSide != nil, let context = comment.diffProvenance?.diffContext,
    context.repoRoot == comment.location.rootPath,
    context.selectedFile != nil
  else { return nil }
  return ComposerDiffCommentTarget(
    comment: comment, context: context.replacingRendererRestoreState(DiffPaneRendererRestoreState()))
}

/// Opens the comment's Diff pane through the server, focuses it on this Mac and calls `reveal`.
/// Returns whether the pane opened.
@MainActor
@discardableResult
func openComposerDiffComment(
  _ target: ComposerDiffCommentTarget, tabID: WorkspaceTabID, sourcePaneID: PaneContentID?,
  opener: DiffPaneOpener, mayFocus: TerminalLinkOpener.FocusGuard? = nil,
  reveal: (PaneContentID, ComposerSourceComment) -> Void
) async -> Bool {
  // The reveal activates the commented file itself.
  let outcome = await opener.open(
    target.context, in: tabID, sourcePaneID: sourcePaneID, mayFocus: mayFocus,
    activatesFile: false)
  guard case .opened(let paneID) = outcome else { return false }
  reveal(paneID, target.comment)
  return true
}

@MainActor
extension IbudoRuntime {
  func observeOwnerComposerTabs() {
    composerCommentObserver?.observe(workspaceServices.isLocal ? [selectedWorkspaceTabStore.selectedTabID] : [])
  }

  func removeComposerComments(
    tabID: WorkspaceTabID, commentID: ComposerSourceCommentID? = nil
  ) -> ComposerActionUpdateResult {
    guard let store = tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID })
    else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
    if let observer = composerCommentObserver {
      let ids = commentID.map { [$0] } ?? tab.composerState.composerDraft.sourceComments.map(\.id)
      guard observer.remove(ids, tabID: tabID)
      else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
    } else {
      let result = if let commentID {
        store.removeComposerSourceComment(commentID, for: tabID)
      } else {
        store.removeAllComposerSourceComments(for: tabID)
      }
      guard case .updated = result
      else { return .unavailable(ComposerCommentActionHandlers.missingComment) }
      refreshActionContextProjection()
    }
    return .updated
  }

  func composerCommentSourceIsAvailable(_ comment: ComposerSourceComment, tabID: WorkspaceTabID) -> Bool {
    guard let context = workspaceStore.workspace(containingTabID: tabID),
      let tab = context.tabStore.tabs.first(where: { $0.id == tabID })
    else { return false }
    if comment.location.ownerFile != nil {
      return comment.diffSide == nil || ownerFileDiffContext(comment, in: tab, workspaceID: context.workspaceID) != nil
    }
    guard let remote = comment.location.remote else { return true }
    guard tab.paneContents.contains(where: {
      $0.id == remote.sourcePaneContentID && $0.sshTerminalContext?.launchIdentity == remote.launchIdentity
    }) else { return false }
    if comment.diffSide != nil {
      guard let captured = comment.diffProvenance?.diffContext,
        captured.sourceWorkspaceID == context.workspaceID, captured.sourceWorkspaceTabID == tabID
      else { return false }
      if gitFocusedRepoRuntimeStore.executionRuntime?.commentBundle(for: comment) != nil { return true }
      return sshDiffCommentRecoverySource(comment, tabID: tabID) != nil
    }
    return liveComposerCommentPreviewTarget(comment, for: remote, tabID: tabID) != nil
  }

  func sshDiffCommentRecoverySource(
    _ comment: ComposerSourceComment, tabID: WorkspaceTabID
  ) -> GitRepositoryExecutionRuntime.RemoteSource? {
    guard let paneID = comment.location.remote?.sourcePaneContentID,
      let live = refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)?.resolvedTerminalContext
    else { return nil }
    return GitRepositoryExecutionRuntime.RemoteSource.commentRecovery(
      comment, live: live, registry: terminalRuntimeRegistry, trace: runtimeTraceRecorder)
  }

  func liveComposerCommentPreviewTarget(
    _ comment: ComposerSourceComment, for remote: RemoteFileLocation, tabID: WorkspaceTabID
  ) -> TerminalContextTarget? {
    if let live = filePreviewRuntimeStore.remoteRuntime?.commentTarget(for: remote),
      comment.matchesLiveRemoteTarget(live) { return live }
    guard let live = refreshedTerminalLikeContext(paneID: remote.sourcePaneContentID, tabID: tabID)?
      .resolvedTerminalContext?.contextTarget,
      comment.matchesLiveRemoteTarget(live),
      (try? terminalRuntimeRegistry.captureRemoteResourceSource(target: live, root: remote.rootPath)) != nil
    else { return nil }
    return live
  }
}

@MainActor
extension ForwardedWorkspaceGraph {
  func composerCommentSourceIsAvailable(_ comment: ComposerSourceComment, tabID: WorkspaceTabID) -> Bool {
    guard isDisplayed, servicesAvailable,
      let tab = workspaceStore.selectedTabStore.selectedTab, tab.id == tabID
    else { return false }
    if comment.location.ownerFile != nil {
      if comment.diffSide == nil { return files.supports(ForwardedFilesRuntime.previewMethods) }
      return git != nil && ownsDisplayedGit()
        && ownerFileDiffContext(comment, in: tab, workspaceID: workspaceStore.selectedWorkspaceID) != nil
    }
    guard let remote = comment.location.remote else { return false }
    if comment.diffSide == nil {
      return files.liveCommentTarget(comment, location: remote, tabID: tabID) != nil
    }
    guard let git, ownsDisplayedGit(), let context = comment.diffProvenance?.diffContext,
      context.sourceWorkspaceID == workspaceStore.selectedWorkspaceID, context.sourceWorkspaceTabID == tabID,
      tab.paneContents.contains(where: {
        $0.id == remote.sourcePaneContentID && $0.sshTerminalContext?.launchIdentity == remote.launchIdentity
      })
    else { return false }
    if git.store.executionRuntime?.commentBundle(for: comment) != nil { return true }
    return sshDiffCommentRecoverySource(comment, git: git, tabID: tabID) != nil
  }

  private func sshDiffCommentRecoverySource(
    _ comment: ComposerSourceComment, git: ForwardedGitRuntime, tabID: WorkspaceTabID
  ) -> GitRepositoryExecutionRuntime.RemoteSource? {
    guard let paneID = comment.location.remote?.sourcePaneContentID,
      let live = liveSSHContext(paneID: paneID, tabID: tabID)
    else { return nil }
    return git.commentRecoverySource(comment, live: live)
  }

  func openComposerSourceComment(
    _ commentID: ComposerSourceCommentID, tabID: WorkspaceTabID
  ) -> ComposerActionUpdateResult {
    let result: ComposerActionUpdateResult
    switch composerCommentOpenStep(commentID, tabID: tabID) {
    case .finished(let finished): return finished
    case .file(let file):
      result = openHostFileComment(file, dispatch: { dispatch($0) })
    case .ssh(let comment):
      result = composerRemoteOpenResult(files.openSSHComment(comment, tabID: tabID))
    }
    refreshProjection()
    return result
  }

  /// Returns once the preview holds the keyboard, for the palette, which restores focus after.
  func openComposerSourceCommentAsync(
    _ commentID: ComposerSourceCommentID, tabID: WorkspaceTabID
  ) async -> ComposerActionUpdateResult {
    let result: ComposerActionUpdateResult
    switch composerCommentOpenStep(commentID, tabID: tabID) {
    case .finished(let finished): return finished
    case .file(let file):
      result = await openHostFileCommentAsync(file) { try? await dispatchAsync($0) }
    case .ssh(let comment):
      result = composerRemoteOpenResult(await files.openSSHCommentAsync(comment, tabID: tabID))
    }
    refreshProjection()
    return result
  }

  private func composerCommentOpenStep(
    _ commentID: ComposerSourceCommentID, tabID: WorkspaceTabID
  ) -> ViewerCommentOpenStep {
    let store = workspaceStore.selectedTabStore
    guard let tab = store.selectedTab, tab.id == tabID,
      let comment = tab.composerState.composerDraft.sourceComments.first(where: { $0.id == commentID })
    else { return .finished(.unavailable(ComposerCommentActionHandlers.missingComment)) }
    guard composerCommentSourceIsAvailable(comment, tabID: tabID)
    else { return .finished(.unavailable(ComposerCommentActionHandlers.missingSource)) }

    if comment.diffSide != nil, let git {
      guard let target = composerDiffCommentTarget(commentID: commentID, tabID: tabID, store: store)
      else {
        refreshProjection()
        return .finished(.unavailable(ComposerCommentActionHandlers.missingSource))
      }
      let opener = git.openingDiffPanes
      let mayFocus = opener.focusGuard(tabID)
      let sourcePaneID = workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID
      Task { @MainActor [self] in
        await openComposerDiffComment(
          target, tabID: tabID, sourcePaneID: sourcePaneID, opener: opener, mayFocus: mayFocus,
          reveal: { paneID, comment in
            let execution = git.store.executionRuntime
            if let bundle = execution?.commentBundle(for: comment) {
              execution?.capture(bundle, paneID: paneID)
            } else if let source = sshDiffCommentRecoverySource(comment, git: git, tabID: tabID) {
              execution?.prepareCommentRecovery(source, paneID: paneID)
            }
            git.diff.revealComposerComment(comment, for: paneID)
          })
      }
      refreshProjection()
      return .finished(.updated)
    } else if let file = comment.location.ownerFile {
      // The owner's file service needs a root even for a standalone absolute path.
      guard let rootedFile = try? LocalFileLocation(
        path: file.path, rootPath: file.rootPath ?? (file.path as NSString).deletingLastPathComponent)
      else { return .finished(.unavailable(ComposerCommentActionHandlers.missingSource)) }
      return .file(rootedFile)
    }
    return .ssh(comment)
  }
}

/// What is left to do once a viewer's comment is checked: nothing, or open a preview.
private enum ViewerCommentOpenStep {
  case finished(ComposerActionUpdateResult)
  case file(LocalFileLocation)
  case ssh(ComposerSourceComment)
}

private func ownerFileDiffContext(
  _ comment: ComposerSourceComment, in tab: WorkspaceTabRecord, workspaceID: WorkspaceID
) -> DiffPaneContext? {
  guard let file = comment.location.ownerFile, let context = comment.diffProvenance?.diffContext,
    context.repositoryID.endpoint == .local, context.repoRoot == file.rootPath,
    context.sourceWorkspaceID == workspaceID, context.sourceWorkspaceTabID == tab.id,
    context.selectedFile != nil
  else { return nil }
  return context
}

private func composerSourceOpenFailure() -> ActionDispatchFailure {
  ActionDispatchFailure(
    message: "Comment source could not be opened.",
    diagnostic: ActionDispatchDiagnostic(
      actionID: "composer.comment.open", domain: .system, severity: .error, recovery: .retryable,
      message: "Comment source could not be opened.", diagnosticCode: "composer_comment_open_failed"))
}
