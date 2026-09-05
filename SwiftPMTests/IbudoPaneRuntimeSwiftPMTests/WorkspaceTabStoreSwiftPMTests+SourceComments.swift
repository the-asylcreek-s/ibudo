import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func testSourceCommentMutationsAreExplicitTabAndIsolated() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let first = try sourceComment(id: "first", startLine: 1, endLine: 1)
    let second = try sourceComment(id: "second", startLine: 2, endLine: 2)
    let firstTabUpdatedAt = store.tabs[0].updatedAt
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(store.addComposerSourceComment(second, for: "tab-2"), .updated("tab-2"))

    expectEqual(store.addComposerSourceComment(first, for: "tab-1"), .updated("tab-1"))
    expectEqual(
      store.updateComposerSourceComment(first.id, commentText: " edited ", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(store.updateComposerDraftBody("first body", for: "tab-1"), .updated("tab-1"))
    expectEqual(store.removeComposerSourceComment(first.id, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.addComposerSourceComment(first, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.removeAllComposerSourceComments(for: "tab-1"), .updated("tab-1"))
    expectEqual(store.addComposerSourceComment(first, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.clearComposerDraft(for: "tab-1"), .updated("tab-1"))

    expectEqual(draft(in: store, tabID: "tab-1"), ComposerDraft())
    expectEqual(draft(in: store, tabID: "tab-2"), ComposerDraft(sourceComments: [second]))
    expectEqual(store.tabs.first { $0.id == "tab-1" }?.updatedAt, firstTabUpdatedAt)
    expectEqual(store.selectedTabID, "tab-2")
  }

  @Test func testMissingAndInvalidSourceCommentMutationsDoNotChangeAnyDraft() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comment = try sourceComment(id: "existing", startLine: 4, endLine: 6)
    let missingID = ComposerSourceCommentID("missing")
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
    let before = store.tabs.map(\.composerState)

    expectEqual(
      store.addComposerSourceComment(comment, for: "missing-tab"),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.updateComposerSourceComment(comment.id, commentText: "new", for: "missing-tab"),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.removeComposerSourceComment(comment.id, for: "missing-tab"),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.removeAllComposerSourceComments(for: "missing-tab"),
      .tabNotFound("missing-tab")
    )
    expectEqual(store.clearComposerDraft(for: "missing-tab"), .tabNotFound("missing-tab"))
    expectEqual(
      store.clearComposerDraft(
        matchingSubmittedDraft: ComposerDraft(),
        forSubmittedTabID: "missing-tab"
      ),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.updateComposerSourceComment(missingID, commentText: "new", for: "tab-1"),
      .commentNotFound(missingID)
    )
    expectEqual(
      store.updateComposerSourceComment(comment.id, commentText: " \n\t ", for: "tab-1"),
      .invalidComment(.emptyCommentText)
    )
    expectEqual(
      store.removeComposerSourceComment(missingID, for: "tab-1"), .commentNotFound(missingID))
    expectEqual(store.tabs.map(\.composerState), before)
  }

  @Test func testDuplicateAdjacentAndOverlappingCommentsRemainIndependentAndOrdered() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comments = [
      try sourceComment(id: "duplicate-1", startLine: 2, endLine: 4),
      try sourceComment(id: "duplicate-2", startLine: 2, endLine: 4),
      try sourceComment(id: "adjacent", startLine: 5, endLine: 5),
      try sourceComment(id: "overlap", startLine: 3, endLine: 6),
    ]

    for comment in comments {
      expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
    }
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, comments)

    expectEqual(
      store.updateComposerSourceComment(
        comments[1].id,
        commentText: "second duplicate",
        for: "tab-1"
      ),
      .updated("tab-1")
    )
    let updated = try #require(draft(in: store, tabID: "tab-1")?.sourceComments)
    expectEqual(updated.map(\.id), comments.map(\.id))
    expectEqual(updated[0].commentText, comments[0].commentText)
    expectEqual(updated[1].commentText, "second duplicate")

    expectEqual(store.removeComposerSourceComment(comments[0].id, for: "tab-1"), .updated("tab-1"))
    expectEqual(
      draft(in: store, tabID: "tab-1")?.sourceComments.map(\.id),
      Array(comments.dropFirst()).map(\.id)
    )
  }

  @Test func testCommentTextUpdateChangesOnlyTrimmedTextAndPreservesTruncatedProvenance() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let selectedText = String(
      repeating: "a", count: ComposerSourceComment.selectedTextUTF8ByteLimit + 1)
    let original = try sourceComment(
      id: "truncated",
      path: "/workspace/Sources/Feature.swift",
      startLine: 7,
      endLine: 11,
      selectedText: selectedText,
      commentText: "old"
    )
    expectEqual(store.addComposerSourceComment(original, for: "tab-1"), .updated("tab-1"))

    expectEqual(
      store.updateComposerSourceComment(
        original.id, commentText: "  replacement\n  ", for: "tab-1"),
      .updated("tab-1")
    )

    let updated = try #require(draft(in: store, tabID: "tab-1")?.sourceComments.first)
    expectEqual(updated.id, original.id)
    expectEqual(updated.location, original.location)
    expectEqual(updated.lineRange, original.lineRange)
    expectEqual(updated.selectedText, original.selectedText)
    expectEqual(updated.selectedTextWasTruncated, true)
    expectEqual(updated.commentText, "replacement")
  }

  @Test func testRemoveAllPreservesBodyPresentationAndFocusWhileWholeClearRemovesContent() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comment = try sourceComment(id: "comment", startLine: 8, endLine: 8)
    let presentation = ComposerPresentationState(
      isVisible: true,
      drawerState: .expanded,
      sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed),
      focusRequestNonce: 7
    )
    expectEqual(store.updateComposerDraftBody("keep body", for: "tab-1"), .updated("tab-1"))
    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.updateComposerPresentation(presentation, for: "tab-1"), .updated("tab-1"))
    let focus = store.selectedTab?.focusState
    let target = store.selectedTabComposerTargetAvailability

    expectEqual(store.removeAllComposerSourceComments(for: "tab-1"), .updated("tab-1"))
    expectEqual(draft(in: store, tabID: "tab-1"), ComposerDraft(bodyText: "keep body"))
    expectEqual(
      store.selectedTab?.composerState.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .expanded,
        focusRequestNonce: 7
      )
    )
    expectEqual(store.selectedTab?.focusState, focus)

    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.updateComposerPresentation(presentation, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.clearComposerDraft(for: "tab-1"), .updated("tab-1"))
    expectEqual(draft(in: store, tabID: "tab-1"), ComposerDraft())
    var clearedPresentation = presentation
    clearedPresentation.sendError = nil
    expectEqual(store.selectedTab?.composerState.presentation, clearedPresentation)
    expectEqual(store.selectedTab?.focusState, focus)
    expectEqual(store.selectedTabComposerTargetAvailability, target)
  }

  @Test func testConditionalWholeDraftClearOnlyClearsExactSubmittedSnapshot() throws {
    let comment = try sourceComment(id: "comment", startLine: 9, endLine: 9)
    let added = try sourceComment(id: "added", startLine: 10, endLine: 10)
    let submitted = ComposerDraft(bodyText: "submitted", sourceComments: [comment])
    let mutations: [(WorkspaceTabStore) -> Void] = [
      { store in _ = store.updateComposerDraftBody("new body", for: "tab-1") },
      { store in _ = store.addComposerSourceComment(added, for: "tab-1") },
      { store in
        _ = store.updateComposerSourceComment(comment.id, commentText: "new comment", for: "tab-1")
      },
      { store in _ = store.removeComposerSourceComment(comment.id, for: "tab-1") },
      { store in _ = store.removeAllComposerSourceComments(for: "tab-1") },
    ]

    for mutate in mutations {
      let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
      expectEqual(
        store.updateComposerDraftBody(submitted.bodyText, for: "tab-1"), .updated("tab-1"))
      expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
      mutate(store)
      let newerDraft = draft(in: store, tabID: "tab-1")
      let failedSendError = ComposerSendErrorState.deliveryFailed(
        diagnosticCode: .terminalPasteBindingFailed
      )
      expectEqual(
        store.updateComposerPresentation(
          ComposerPresentationState(sendError: failedSendError),
          for: "tab-1"
        ),
        .updated("tab-1")
      )

      expectEqual(
        store.clearComposerDraft(
          matchingSubmittedDraft: submitted,
          forSubmittedTabID: "tab-1"
        ),
        .updated("tab-1")
      )
      expectEqual(draft(in: store, tabID: "tab-1"), newerDraft)
      expectEqual(store.tabs[0].composerState.presentation.sendError, failedSendError)
    }

    let matchingStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(
      matchingStore.updateComposerDraftBody(submitted.bodyText, for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(
      matchingStore.addComposerSourceComment(comment, for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(
      matchingStore.clearComposerDraft(
        matchingSubmittedDraft: submitted,
        forSubmittedTabID: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(draft(in: matchingStore, tabID: "tab-1"), ComposerDraft())
  }

  @Test func testConditionalWholeDraftClearIsIsolatedToSubmittedTab() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let firstComment = try sourceComment(id: "first", startLine: 4, endLine: 4)
    let secondComment = try sourceComment(id: "second", startLine: 8, endLine: 9)
    let submitted = ComposerDraft(bodyText: "first body", sourceComments: [firstComment])
    let secondDraft = ComposerDraft(bodyText: "second body", sourceComments: [secondComment])
    expectEqual(store.updateComposerDraftBody(submitted.bodyText, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.addComposerSourceComment(firstComment, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(
      store.updateComposerDraftBody(secondDraft.bodyText, for: "tab-2"), .updated("tab-2"))
    expectEqual(store.addComposerSourceComment(secondComment, for: "tab-2"), .updated("tab-2"))

    expectEqual(
      store.clearComposerDraft(
        matchingSubmittedDraft: submitted,
        forSubmittedTabID: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(draft(in: store, tabID: "tab-1"), ComposerDraft())
    expectEqual(draft(in: store, tabID: "tab-2"), secondDraft)

    expectEqual(store.updateComposerDraftBody("newer first body", for: "tab-1"), .updated("tab-1"))
    let newerFirstDraft = try #require(draft(in: store, tabID: "tab-1"))
    expectEqual(
      store.clearComposerDraft(
        matchingSubmittedDraft: submitted,
        forSubmittedTabID: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(draft(in: store, tabID: "tab-1"), newerFirstDraft)
    expectEqual(draft(in: store, tabID: "tab-2"), secondDraft)
  }

  @Test func testBodyAndCommentMutationsClearSendErrorsAndPreserveOtherDraftContent() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comment = try sourceComment(id: "comment", startLine: 12, endLine: 14)
    let next = try sourceComment(id: "next", startLine: 15, endLine: 15)
    let error = ComposerSendErrorState.deliveryFailed(
      diagnosticCode: .terminalPasteBindingFailed
    )
    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(sendError: error),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    expectEqual(store.updateComposerDraftBody("snippet body", for: "tab-1"), .updated("tab-1"))
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [comment])
    expectEqual(store.tabs[0].composerState.presentation.sendError, nil)

    let commentMutations: [(WorkspaceTabStore) -> WorkspaceTabComposerMutationResult] = [
      { store in store.addComposerSourceComment(next, for: "tab-1") },
      { store in
        store.updateComposerSourceComment(comment.id, commentText: "updated", for: "tab-1")
      },
      { store in store.removeComposerSourceComment(comment.id, for: "tab-1") },
    ]
    for mutation in commentMutations {
      let mutationStore = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
      expectEqual(
        mutationStore.updateComposerDraftBody("snippet body", for: "tab-1"),
        .updated("tab-1")
      )
      expectEqual(
        mutationStore.addComposerSourceComment(comment, for: "tab-1"),
        .updated("tab-1")
      )
      expectEqual(
        mutationStore.updateComposerPresentation(
          ComposerPresentationState(sendError: error),
          for: "tab-1"
        ),
        .updated("tab-1")
      )
      expectEqual(mutation(mutationStore), .updated("tab-1"))
      expectEqual(mutationStore.tabs[0].composerState.presentation.sendError, nil)
      expectEqual(mutationStore.tabs[0].composerState.composerDraft.bodyText, "snippet body")
    }
  }

  @Test func testSelectionPresentationAndClosingKeepCommentOwnershipTabScoped() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let first = try sourceComment(id: "first", startLine: 1, endLine: 1)
    let second = try sourceComment(id: "second", startLine: 2, endLine: 2)
    expectEqual(store.addComposerSourceComment(first, for: "tab-1"), .updated("tab-1"))
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(store.addComposerSourceComment(second, for: "tab-2"), .updated("tab-2"))

    expectEqual(store.selectTab("tab-1"), .selected("tab-1"))
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(isVisible: true, drawerState: .expanded),
        for: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(store.selectTab("tab-2"), .selected("tab-2"))
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [first])
    expectEqual(draft(in: store, tabID: "tab-2")?.sourceComments, [second])

    expectEqual(store.closeTab("tab-1"), .closed(selectedTabID: "tab-2"))
    #expect(!store.tabs.contains { $0.id == "tab-1" })
    expectEqual(draft(in: store, tabID: "tab-2")?.sourceComments, [second])
  }

  @Test func testPresentationTargetAndFilePreviewTransitionsPreserveComments() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let comment = try sourceComment(id: "comment", startLine: 20, endLine: 22)
    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))

    for presentation in [
      ComposerPresentationState(isVisible: false, drawerState: .compact),
      ComposerPresentationState(isVisible: true, drawerState: .compact),
      ComposerPresentationState(isVisible: true, drawerState: .expanded),
      ComposerPresentationState(isVisible: false, drawerState: .expanded),
    ] {
      expectEqual(store.updateComposerPresentation(presentation, for: "tab-1"), .updated("tab-1"))
      expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [comment])
    }

    guard case .created(let secondTerminalID) = store.createLocalTerminalPane(in: "tab-1") else {
      Issue.record("Expected second terminal creation")
      return
    }
    expectEqual(store.selectedTabComposerTargetAvailability.target?.paneContentID, secondTerminalID)
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [comment])
    expectEqual(store.focusPaneContent("pane-1", in: "tab-1"), .focused("pane-1"))
    expectEqual(store.selectedTabComposerTargetAvailability.target?.paneContentID, "pane-1")
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [comment])

    let originalContext = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/workspace/Sources/App.swift"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 20, column: 0, verticalOffset: 40),
      selection: FilePreviewSelection(range: 4..<12)
    )
    let refreshedContext = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "Sources/App.swift", rootPath: "/workspace"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 25, column: 0, verticalOffset: 60),
      selection: FilePreviewSelection(range: 8..<16)
    )
    guard
      case .created(let previewID) = store.createOrFocusLocalFilePreviewPane(
        context: originalContext,
        in: "tab-1"
      )
    else {
      Issue.record("Expected file preview creation")
      return
    }
    expectEqual(
      store.createOrFocusLocalFilePreviewPane(context: refreshedContext, in: "tab-1"),
      .focusedExisting(previewID)
    )
    expectEqual(draft(in: store, tabID: "tab-1")?.sourceComments, [comment])
  }

  func sourceComment(
    id: String,
    path: String = "/workspace/File.swift",
    startLine: Int,
    endLine: Int,
    selectedText: String = "let value = 1",
    commentText: String = "comment"
  ) throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID(id),
      location: LocalFileLocation(path: path, rootPath: "/workspace"),
      lineRange: ComposerSourceLineRange(startLine: startLine, endLine: endLine),
      selectedText: selectedText,
      commentText: commentText
    )
  }

  func draft(
    in store: WorkspaceTabStore,
    tabID: WorkspaceTabID
  ) -> ComposerDraft? {
    store.tabs.first { $0.id == tabID }?.composerState.composerDraft
  }
}
