import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class ChangesPaneDiffCommentRuntimeTests: XCTestCase {
  func testCreateImmediatelyPublishesComposerAndInlineAnnotationWithAcknowledgement() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let comment = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    XCTAssertEqual(comment.location.path, "/captured/repo/One.swift")
    XCTAssertEqual(comment.commentText, "explain this")
    XCTAssertEqual(comment.diffSide, .new)
    XCTAssertNotNil(comment.diffProvenance)
    XCTAssertEqual(fixture.publication.projection?.composerDraft.sourceComments, [comment])
    XCTAssertEqual(fixture.publication.count, 1)
    await fixture.harness.waitUntil {
      fixture.harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.changesPane?.comments
        .count == 1
    }
    let pane = try XCTUnwrap(
      fixture.harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.changesPane)
    XCTAssertEqual(pane.comments.first?.commentText, "explain this")
    XCTAssertEqual(
      pane.commentMutationResult, DiffCommentMutationResult(mutationID: "create", succeeded: true))
  }

  func testEditDeleteAndDuplicateCreateAreAuthoritative() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    XCTAssertEqual(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.count, 1)
    let edit = DiffRendererIntent.updateCommentChip(
      DiffCommentUpdateIntent(
        mutationID: "edit", commentID: "comment", commentText: "updated"))
    XCTAssertTrue(fixture.model.consumeRendererIntent(edit, identity: fixture.identity))
    XCTAssertEqual(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first?.commentText,
      "updated")
    let remove = DiffRendererIntent.removeCommentChip(
      DiffCommentRemoveIntent(mutationID: "remove", commentID: "comment"))
    XCTAssertTrue(fixture.model.consumeRendererIntent(remove, identity: fixture.identity))
    XCTAssertTrue(fixture.model.consumeRendererIntent(remove, identity: fixture.identity))
    XCTAssertEqual(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.count, 0)
    XCTAssertEqual(
      fixture.model.commentMutationResult,
      DiffCommentMutationResult(mutationID: "remove", succeeded: true))
  }

  func testSummaryDeletionClearAndSubmittedDraftClearSynchronizeWithoutFocusChanges() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    for index in 0..<3 {
      guard case .requestCommentChip(let original) = fixture.intent else {
        return XCTFail("Missing create")
      }
      let create = DiffRendererIntent.requestCommentChip(
        DiffCommentChipIntent(
          mutationID: "create-\(index)", commentID: "comment", range: original.range,
          commentText: "note"))
      XCTAssertTrue(fixture.model.consumeRendererIntent(create, identity: fixture.identity))
      await fixture.harness.waitUntil {
        fixture.harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.changesPane?
          .comments.count == 1
      }
      switch index {
      case 0:
        _ = fixture.store.removeComposerSourceComment(
          ComposerSourceCommentID("comment"), for: fixture.store.selectedTabID)
      case 1: _ = fixture.store.removeAllComposerSourceComments(for: fixture.store.selectedTabID)
      default:
        let submitted = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft)
        _ = fixture.store.clearComposerDraft(
          matchingSubmittedDraft: submitted, forSubmittedTabID: fixture.store.selectedTabID)
      }
      await fixture.harness.waitUntil {
        fixture.harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.changesPane?
          .comments.isEmpty == true
      }
    }
  }

  func testStaleIdentityInvalidTextAndChangedSourceCannotMutate() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let stale = DiffRendererIdentity(
      requestID: "stale", paneID: fixture.identity.paneID,
      documentID: fixture.identity.documentID, generation: fixture.identity.generation)
    XCTAssertFalse(fixture.model.consumeRendererIntent(fixture.intent, identity: stale))
    XCTAssertNil(fixture.model.commentMutationResult)
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    XCTAssertFalse(
      fixture.model.consumeRendererIntent(
        .updateCommentChip(
          DiffCommentUpdateIntent(
            mutationID: "invalid", commentID: "comment", commentText: " \n")),
        identity: fixture.identity))
    XCTAssertEqual(
      fixture.model.commentMutationResult,
      DiffCommentMutationResult(mutationID: "invalid", succeeded: false))
    let doc = try XCTUnwrap(fixture.model.lastSafeDocument)
    fixture.model.lastSafeDocument = DiffDocument(
      documentID: doc.documentID, sourceKey: "other-mode",
      generation: doc.generation, files: doc.files, summary: doc.summary,
      renderPolicy: doc.renderPolicy,
      capabilities: doc.capabilities, fileRail: doc.fileRail)
    XCTAssertTrue(
      fixture.model.projectedComments(in: try XCTUnwrap(fixture.model.lastSafeDocument)).isEmpty)
    XCTAssertFalse(
      fixture.model.consumeRendererIntent(
        .removeCommentChip(
          DiffCommentRemoveIntent(
            mutationID: "wrong-mode", commentID: "comment")), identity: fixture.identity))
    XCTAssertEqual(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.count, 1)
    fixture.model.generation += 1
    XCTAssertFalse(fixture.model.consumeRendererIntent(fixture.intent, identity: stale))
  }

  func testRefreshRetainsSafeAnnotationsButRejectsMutations() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let document = try XCTUnwrap(fixture.model.lastSafeDocument)
    fixture.model.presentationState = .refreshing
    XCTAssertEqual(fixture.model.projectedComments(in: document).map(\.commentID), ["comment"])
    XCTAssertFalse(
      fixture.model.consumeRendererIntent(
        .updateCommentChip(
          DiffCommentUpdateIntent(
            mutationID: "refresh-edit", commentID: "comment", commentText: "replacement")),
        identity: fixture.identity))
    XCTAssertEqual(
      fixture.model.commentMutationResult,
      DiffCommentMutationResult(mutationID: "refresh-edit", succeeded: false))
    XCTAssertEqual(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first?.commentText,
      "explain this")
  }

  func testUnchangedCommentSurvivesCompleteRefreshWithNewLineIdentities() async throws {
    try await assertCommentSurvivesRefresh(metadataOnly: false)
  }

  func testUnchangedCommentReturnsAfterRefreshedFileIsLoaded() async throws {
    try await assertCommentSurvivesRefresh(metadataOnly: true)
  }

  func testRefreshedFileRequestIsRejectedBeforeRenderAcknowledgementAndAcceptedAfterReady()
    async throws
  {
    try await assertCommentSurvivesRefresh(
      metadataOnly: true, requestBeforeRenderAcknowledgement: true)
  }

  private func assertCommentSurvivesRefresh(
    metadataOnly: Bool, requestBeforeRenderAcknowledgement: Bool = false
  ) async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    fixture.model.refresh()
    await fixture.harness.waitForAcquisitionCount(2)
    let retained = try XCTUnwrap(fixture.model.lastSafeDocument)
    XCTAssertFalse(retained.capabilities.commentChip)
    XCTAssertEqual(fixture.model.projectedComments(in: retained).map(\.commentID), ["comment"])
    let refreshed = fixture.harness.snapshot(
      generation: 2, paths: ["One.swift"], loadState: metadataOnly ? .unloaded : nil)
    let original = refreshed.document
    let document = DiffDocument(
      documentID: original.documentID, sourceKey: original.sourceKey,
      generation: original.generation, files: original.files, summary: original.summary,
      renderPolicy: original.renderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, copy: true, commentChip: true),
      fileRail: original.fileRail)
    let session = try XCTUnwrap(fixture.harness.sessionFactory.sessions.first)
    if requestBeforeRenderAcknowledgement { session.suspendNextRender() }
    fixture.harness.completeNext(
      with: GitChangesDiffSnapshot(
        repoRoot: refreshed.repoRoot, sourceMode: refreshed.sourceMode,
        requestID: refreshed.requestID,
        statusIdentity: refreshed.statusIdentity, classification: refreshed.classification,
        document: document, fileActionsByID: [:]))
    let loadIntent = DiffRendererIntent.requestFileDiff(
      DiffFileDiffRequestIntent(path: try XCTUnwrap(RepositoryRelativePath(rawValue: "One.swift"))))
    let refreshedIdentity = fixture.harness.identity(generation: 2)
    if requestBeforeRenderAcknowledgement {
      await session.waitUntilRenderSuspends()
      XCTAssertEqual(fixture.model.presentationState, .refreshing)
      XCTAssertEqual(session.renderedDocuments.last?.files.first?.loadState, .unloaded)
      XCTAssertFalse(fixture.model.consumeRendererIntent(loadIntent, identity: refreshedIdentity))
      XCTAssertTrue(fixture.harness.fileAcquisitionRequests.isEmpty)
      session.resumeSuspendedRender()
    }
    await fixture.harness.waitUntil { fixture.model.presentationState == .ready }
    if metadataOnly {
      XCTAssertTrue(
        fixture.model.projectedComments(in: try XCTUnwrap(fixture.model.lastSafeDocument)).isEmpty)
      XCTAssertTrue(
        fixture.model.consumeRendererIntent(loadIntent, identity: refreshedIdentity))
      await fixture.harness.waitForFileAcquisitionCount(1)
      let loaded = fixture.harness.snapshot(generation: 2, paths: ["One.swift"])
      fixture.harness.completeNextFile(with: try XCTUnwrap(loaded.document.files.first))
      await fixture.harness.waitUntil {
        fixture.model.lastSafeDocument?.files.first?.loadState == nil
      }
      XCTAssertNotNil(fixture.model.lastSafeDocument?.files.first?.hunks)
    }
    let comments = fixture.model.projectedComments(
      in: try XCTUnwrap(fixture.model.lastSafeDocument))
    XCTAssertEqual(comments.map(\.commentID), ["comment"])
    XCTAssertEqual(comments.first?.fileID, "file-2-0")
    await fixture.harness.waitUntil {
      fixture.harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.changesPane?.comments
        .first?.fileID == "file-2-0"
    }
  }

  func testCommentKeyboardOwnershipRequiresCurrentWebViewFirstResponder() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let host = try XCTUnwrap(fixture.model.handle.hostView)
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    let editor = NSTextView(frame: root.bounds)
    root.addSubview(host)
    host.addSubview(editor)
    let window = NSWindow(
      contentRect: root.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = root
    defer { window.orderOut(nil) }
    XCTAssertTrue(window.makeFirstResponder(editor))
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    XCTAssertFalse(fixture.model.ownsCommentEditorKeyEquivalent(event))
    XCTAssertTrue(
      fixture.model.consumeRendererIntent(.setCommentEditorFocus(true), identity: fixture.identity))
    XCTAssertTrue(fixture.model.ownsCommentEditorKeyEquivalent(event))
    fixture.model.presentationState = .refreshing
    XCTAssertTrue(
      fixture.model.consumeRendererIntent(.setCommentEditorFocus(false), identity: fixture.identity)
    )
    XCTAssertFalse(fixture.model.ownsCommentEditorKeyEquivalent(event))
    XCTAssertTrue(
      fixture.model.consumeRendererIntent(.setCommentEditorFocus(true), identity: fixture.identity))
    XCTAssertTrue(fixture.model.ownsCommentEditorKeyEquivalent(event))
    let unrelated = NSTextView(frame: root.bounds)
    root.addSubview(unrelated)
    XCTAssertTrue(window.makeFirstResponder(unrelated))
    XCTAssertFalse(fixture.model.ownsCommentEditorKeyEquivalent(event))
    XCTAssertTrue(window.makeFirstResponder(editor))
    fixture.model.generation += 1
    XCTAssertFalse(fixture.model.ownsCommentEditorKeyEquivalent(event))
  }

  func testComposerNavigationCreatesAndReusesExactCapturedPaneInOwningTab() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let comment = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let tabID = fixture.store.selectedTabID
    XCTAssertTrue(
      AppShellComposerModel(projection: try XCTUnwrap(fixture.store.selectedTabComposerProjection))
        .sourceCommentRows[0].canOpen)
    var revealed: [PaneContentID] = []
    for _ in 0..<2 {
      XCTAssertTrue(
        openComposerDiffComment(
          commentID: comment.id, tabID: tabID, store: fixture.store,
          openPane: { fixture.store.createOrFocusChangesPane(context: $0, in: tabID) },
          reveal: { paneID, value in
            XCTAssertEqual(value.id, comment.id)
            revealed.append(paneID)
          }))
    }
    XCTAssertEqual(revealed.count, 2)
    XCTAssertEqual(revealed.first, revealed.last)
    let pane = try XCTUnwrap(
      fixture.store.tabs.first?.paneContents.first(where: { $0.id == revealed.first }))
    XCTAssertEqual(pane.changesContext?.repoRoot, "/captured/repo")
    XCTAssertEqual(pane.changesContext?.selectedFile, "One.swift")
    XCTAssertEqual(pane.changesContext?.capturedSource, .workingTree(.workingTree))
    XCTAssertFalse(
      openComposerDiffComment(
        commentID: comment.id, tabID: WorkspaceTabID("other"), store: fixture.store,
        openPane: { _ in
          XCTFail("Wrong owner must not open")
          return .invalidContext
        },
        reveal: { _, _ in XCTFail("Wrong owner must not reveal") }))
  }

  func testRevealRestoresCurrentRangeAndDeletedDraftDoesNotRestoreAgain() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let comment = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let session = try XCTUnwrap(fixture.harness.sessionFactory.sessions.first)
    let initialCount = session.restoredHints.count
    fixture.model.revealComposerComment(comment)
    await fixture.harness.waitUntil { session.restoredHints.count == initialCount + 1 }
    XCTAssertEqual(session.restoredHints.last?.selection?.start.lineID, "line-1-0")
    XCTAssertEqual(session.restoredHints.last?.selection?.start.side, .new)
    _ = fixture.store.removeAllComposerSourceComments(for: fixture.store.selectedTabID)
    fixture.model.revealComposerComment(comment)
    await fixture.harness.waitUntil { fixture.model.fileActivationTask == nil }
    XCTAssertEqual(session.restoredHints.count, initialCount + 1)
  }

  func testCommentRevealKeepsOnlyLatestQueuedActivation() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let first = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let second = try ComposerSourceComment(
      id: ComposerSourceCommentID("second"), location: first.location, lineRange: first.lineRange,
      selectedText: first.selectedText, commentText: "second", diffSide: first.diffSide,
      diffProvenance: first.diffProvenance)
    _ = fixture.store.addComposerSourceComment(second, for: fixture.store.selectedTabID)
    let session = try XCTUnwrap(fixture.harness.sessionFactory.sessions.first)
    fixture.model.presentationState = .refreshing
    fixture.model.revealComposerComment(first)
    fixture.model.revealComposerComment(second)
    fixture.model.revealComposerComment(second)
    XCTAssertEqual(fixture.model.pendingCommentReveal, second.id)
    let initialActivations = session.activatedFileIDs.count
    fixture.model.presentationState = .ready
    fixture.model.deliverPendingFileActivation()
    await fixture.harness.waitUntil { fixture.model.pendingCommentReveal == nil }
    XCTAssertEqual(session.activatedFileIDs.count, initialActivations + 1)
  }

  func testNavigationRetainsCapturedSourceAndUsesRenameDestinationAfterPaneClosed() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let original = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let provenance = try XCTUnwrap(original.diffProvenance)
    let tabID = fixture.store.selectedTabID
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let sources: [CapturedDiffSource] = [
      .workingTree(.staged), .commit(objectID: objectID),
      .stash(ref: "stash@{0}", objectID: objectID),
    ]
    for (index, source) in sources.enumerated() {
      let context = ChangesPaneContext(
        repoRoot: "/captured/repo", sourceWorkspaceID: "workspace", sourceWorkspaceTabID: tabID,
        sourcePaneContentID: "terminal", selectedFile: "New.swift", capturedSource: source)
      let comment = try ComposerSourceComment(
        id: ComposerSourceCommentID("captured-\(index)"),
        location: LocalFileLocation(path: "Old.swift", rootPath: "/captured/repo"),
        lineRange: original.lineRange, selectedText: original.selectedText, commentText: "note",
        diffSide: .old,
        diffProvenance: ComposerDiffProvenance(
          sourceKey: provenance.sourceKey, anchor: provenance.anchor,
          selectedTextDigest: provenance.selectedTextDigest, changesContext: context))
      _ = fixture.store.addComposerSourceComment(comment, for: tabID)
      var opened: PaneContentID?
      XCTAssertTrue(
        openComposerDiffComment(
          commentID: comment.id, tabID: tabID, store: fixture.store,
          openPane: { target in
            XCTAssertEqual(target.capturedSource, source)
            XCTAssertEqual(target.selectedFile, "New.swift")
            return fixture.store.createOrFocusChangesPane(context: target, in: tabID)
          },
          reveal: {
            opened = $0
            XCTAssertEqual($1.location.path, "/captured/repo/Old.swift")
          }))
      _ = fixture.store.closePaneContent(try XCTUnwrap(opened), in: tabID)
      XCTAssertTrue(
        openComposerDiffComment(
          commentID: comment.id, tabID: tabID, store: fixture.store,
          openPane: { fixture.store.createOrFocusChangesPane(context: $0, in: tabID) },
          reveal: { paneID, _ in XCTAssertNotEqual(paneID, opened) }))
    }
  }

  private final class Publication {
    var count = 0
    var projection: WorkspaceTabComposerProjection?
  }

  private func makeFixture() async throws -> Fixture {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    let store = WorkspaceTabStore()
    let tabID = store.selectedTabID
    let publication = Publication()
    model.commentOwner = {
      ChangesPaneCommentOwner(
        store: store, tabID: tabID,
        didMutate: {
          publication.count += 1
          publication.projection = store.selectedTabComposerProjection
        })
    }
    let token = store.observeComposerComments { [weak model] changed in
      if changed == tabID { model?.synchronizeCurrentPresentation() }
    }
    model.cancelCommentObservation = { store.removeComposerCommentObserver(token) }
    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"])
    let original = snapshot.document
    let document = DiffDocument(
      documentID: original.documentID, sourceKey: original.sourceKey,
      generation: original.generation, files: original.files, summary: original.summary,
      renderPolicy: original.renderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, copy: true, commentChip: true),
      fileRail: original.fileRail)
    harness.completeNext(
      with: GitChangesDiffSnapshot(
        repoRoot: snapshot.repoRoot, sourceMode: snapshot.sourceMode, requestID: snapshot.requestID,
        statusIdentity: snapshot.statusIdentity, classification: snapshot.classification,
        document: document, fileActionsByID: [:]))
    await harness.waitUntil { model.presentationState == .ready }
    let file = try XCTUnwrap(document.files.first)
    let line = try XCTUnwrap(file.hunks?.first?.lines.first)
    let range = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: file.fileID, lineID: line.lineID, side: .new, offset: 0),
      end: DiffLineAnchor(
        fileID: file.fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    return Fixture(
      harness: harness, model: model, store: store,
      identity: harness.identity(generation: 1),
      intent: .requestCommentChip(
        DiffCommentChipIntent(
          mutationID: "create", commentID: "comment", range: range, commentText: "  explain this  ")
      ),
      publication: publication)
  }

  @MainActor
  private struct Fixture {
    let harness: ChangesPaneRuntimeHarness
    let model: ChangesPaneRuntimeModel
    let store: WorkspaceTabStore
    let identity: DiffRendererIdentity
    let intent: DiffRendererIntent
    let publication: Publication

    func close() {
      model.cancel()
      harness.cancelAll()
    }
  }
}
