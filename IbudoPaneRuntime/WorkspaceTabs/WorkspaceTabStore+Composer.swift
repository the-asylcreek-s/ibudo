import Foundation
import IbudoCore

extension WorkspaceTabStore {
  public func observeComposerDraft(_ observer: @escaping (WorkspaceTabID) -> Void) -> UUID {
    let token = UUID()
    composerDraftObservers[token] = observer
    return token
  }

  public func removeComposerDraftObserver(_ token: UUID) {
    composerDraftObservers.removeValue(forKey: token)
  }

  private func publishComposerDraft(for id: WorkspaceTabID) {
    for observer in Array(composerDraftObservers.values) { observer(id) }
  }

  public func observeComposerComments(_ observer: @escaping (WorkspaceTabID) -> Void) -> UUID {
    let token = UUID()
    composerCommentObservers[token] = observer
    return token
  }

  public func removeComposerCommentObserver(_ token: UUID) {
    composerCommentObservers.removeValue(forKey: token)
  }

  private func publishComposerComments(for id: WorkspaceTabID) {
    publishComposerDraft(for: id)
    for observer in Array(composerCommentObservers.values) { observer(id) }
  }

  public var selectedTabComposerState: ComposerTabState? {
    selectedTab?.composerState
  }

  public var selectedTabComposerProjection: WorkspaceTabComposerProjection? {
    guard let composerState = selectedTabComposerState else {
      return nil
    }

    return WorkspaceTabComposerProjection(
      workspaceTabID: selectedTabID,
      composerDraft: composerState.composerDraft,
      presentation: composerState.presentation,
      targetAvailability: selectedTabComposerTargetAvailability
    )
  }

  public var selectedTabComposerTargetAvailability: ComposerTargetAvailability {
    ComposerTargetResolver.resolve(tabs: tabs, selectedTabID: selectedTabID)
  }

  public func updateComposerState(
    draft: String,
    isExpanded: Bool,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return
    }

    tabs[index].composerState.composerDraft.bodyText = draft
    tabs[index].composerState.presentation = ComposerPresentationState(
      isVisible: false,
      drawerState: isExpanded ? .expanded : .compact
    )
    publishComposerDraft(for: id)
  }

  public func composerTargetAvailability(
    for tabID: WorkspaceTabID
  ) -> ComposerTargetAvailability {
    ComposerTargetResolver.resolve(tabs: tabs, selectedTabID: selectedTabID, tabID: tabID)
  }

  @discardableResult
  public func updateComposerDraftBody(
    _ bodyText: String,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.composerDraft.bodyText = bodyText
    tabs[index].composerState.presentation.sendError = nil
    publishComposerDraft(for: id)
    return .updated(id)
  }

  @discardableResult
  public func projectComposerSourceComments(
    _ comments: [ComposerSourceComment], for id: WorkspaceTabID
  ) -> Bool {
    guard let index = tabs.firstIndex(where: { $0.id == id }),
      tabs[index].composerState.composerDraft.sourceComments != comments
    else { return false }
    tabs[index].composerState.composerDraft.sourceComments = comments
    publishComposerComments(for: id)
    return true
  }

  @discardableResult
  public func addComposerSourceComment(
    _ comment: ComposerSourceComment,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.composerDraft.sourceComments.append(comment)
    tabs[index].composerState.presentation.sendError = nil
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func updateComposerSourceComment(
    _ commentID: ComposerSourceCommentID,
    commentText: String,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }
    guard
      let commentIndex = tabs[tabIndex].composerState.composerDraft.sourceComments.firstIndex(
        where: { $0.id == commentID }
      )
    else {
      return .commentNotFound(commentID)
    }

    guard
      let updatedComment = try? tabs[tabIndex].composerState.composerDraft.sourceComments[
        commentIndex
      ].updatingCommentText(commentText)
    else {
      return .invalidComment(.emptyCommentText)
    }

    tabs[tabIndex].composerState.composerDraft.sourceComments[commentIndex] = updatedComment
    tabs[tabIndex].composerState.presentation.sendError = nil
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func removeComposerSourceComment(
    _ commentID: ComposerSourceCommentID,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let tabIndex = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }
    guard
      let commentIndex = tabs[tabIndex].composerState.composerDraft.sourceComments.firstIndex(
        where: { $0.id == commentID }
      )
    else {
      return .commentNotFound(commentID)
    }

    tabs[tabIndex].composerState.composerDraft.sourceComments.remove(at: commentIndex)
    tabs[tabIndex].composerState.presentation.sendError = nil
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func removeAllComposerSourceComments(
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.composerDraft.sourceComments.removeAll()
    tabs[index].composerState.presentation.sendError = nil
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func clearComposerDraft(
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.composerDraft = ComposerDraft()
    tabs[index].composerState.presentation.sendError = nil
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func clearComposerDraft(
    matchingSubmittedDraft submittedDraft: ComposerDraft,
    forSubmittedTabID id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    guard tabs[index].composerState.composerDraft == submittedDraft else {
      return .updated(id)
    }

    tabs[index].composerState.composerDraft = ComposerDraft()
    publishComposerComments(for: id)
    return .updated(id)
  }

  @discardableResult
  public func clearComposerDraftBody(
    for id: WorkspaceTabID,
    now: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    updateComposerDraftBody("", for: id, now: now)
  }

  @discardableResult
  public func clearComposerDraftBody(
    matchingSubmittedBody submittedBody: String,
    forSubmittedTabID id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    if tabs[index].composerState.composerDraft.bodyText == submittedBody {
      tabs[index].composerState.composerDraft.bodyText = ""
      publishComposerDraft(for: id)
    }
    return .updated(id)
  }

  @discardableResult
  public func updateComposerPresentation(
    _ presentation: ComposerPresentationState,
    for id: WorkspaceTabID,
    now _: Date = Date()
  ) -> WorkspaceTabComposerMutationResult {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .tabNotFound(id)
    }

    tabs[index].composerState.presentation = presentation
    return .updated(id)
  }
}
