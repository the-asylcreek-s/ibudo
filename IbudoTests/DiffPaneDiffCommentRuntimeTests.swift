import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class DiffPaneDiffCommentRuntimeTests: XCTestCase {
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
      fixture.harness.sessionFactory.sessions.first?.diffPaneUpdates.last?.diffPane?.comments
        .count == 1
    }
    let pane = try XCTUnwrap(
      fixture.harness.sessionFactory.sessions.first?.diffPaneUpdates.last?.diffPane)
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
        fixture.harness.sessionFactory.sessions.first?.diffPaneUpdates.last?.diffPane?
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
        fixture.harness.sessionFactory.sessions.first?.diffPaneUpdates.last?.diffPane?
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

  func testRefreshRetainsSafeAnnotationsAndAcceptedCommentAuthority() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let document = try XCTUnwrap(fixture.model.lastSafeDocument)
    fixture.model.presentationState = .refreshing
    XCTAssertEqual(fixture.model.projectedComments(in: document).map(\.commentID), ["comment"])
    XCTAssertTrue(
      fixture.model.consumeRendererIntent(
        .updateCommentChip(
          DiffCommentUpdateIntent(
            mutationID: "refresh-edit", commentID: "comment", commentText: "replacement")),
        identity: fixture.identity))
    XCTAssertEqual(
      fixture.model.commentMutationResult,
      DiffCommentMutationResult(mutationID: "refresh-edit", succeeded: true))
    XCTAssertEqual(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first?.commentText,
      "replacement")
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
    XCTAssertTrue(retained.capabilities.commentChip)
    XCTAssertEqual(fixture.model.projectedComments(in: retained).map(\.commentID), ["comment"])
    let refreshed = fixture.harness.snapshot(
      generation: 1, paths: metadataOnly ? ["One.swift", "Two.swift"] : ["One.swift"],
      loadState: metadataOnly ? .unloaded : nil)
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
      with: GitWorkingTreeDiffSnapshot(
        repoRoot: refreshed.repoRoot, 
        requestID: refreshed.requestID,
        statusIdentity: refreshed.statusIdentity, classification: refreshed.classification,
        document: document, fileActionsByID: [:]))
    if metadataOnly {
      await fixture.harness.waitForFileAcquisitionCount(1)
      let loaded = fixture.harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"])
      fixture.harness.completeNextFile(with: try XCTUnwrap(loaded.document.files.first))
    }
    let loadIntent = DiffRendererIntent.requestFileDiff(
      DiffFileDiffRequestIntent(path: try XCTUnwrap(RepositoryRelativePath(rawValue: "Two.swift"))))
    var refreshedIdentity = fixture.harness.identity(generation: 1)
    if requestBeforeRenderAcknowledgement {
      await session.waitUntilRenderSuspends()
      XCTAssertEqual(fixture.model.presentationState, .ready)
      XCTAssertNil(session.renderedDocuments.last?.files.first?.loadState)
      XCTAssertEqual(session.renderedDocuments.last?.files.last?.loadState, .unloaded)
      XCTAssertFalse(fixture.model.consumeRendererIntent(loadIntent, identity: refreshedIdentity))
      refreshedIdentity = try XCTUnwrap(session.renderedIdentities.last)
      XCTAssertNotNil(fixture.model.nativeSupport(identity: refreshedIdentity) { _, _, _ in nil })
      XCTAssertEqual(fixture.harness.fileAcquisitionRequests.count, 1)
      session.resumeSuspendedRender()
    }
    await fixture.model.automaticRefreshTask?.value
    refreshedIdentity = try XCTUnwrap(session.renderedIdentities.last)
    if metadataOnly {
      XCTAssertEqual(
        fixture.model.projectedComments(in: try XCTUnwrap(fixture.model.lastSafeDocument)).map(\.commentID), ["comment"])
      XCTAssertTrue(
        fixture.model.consumeRendererIntent(loadIntent, identity: refreshedIdentity))
      await fixture.harness.waitForFileAcquisitionCount(2)
      let loaded = fixture.harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"])
      fixture.harness.completeNextFile(with: try XCTUnwrap(loaded.document.files.last))
      await fixture.harness.waitUntil {
        fixture.model.lastSafeDocument?.files.last?.loadState == nil
      }
      XCTAssertNotNil(fixture.model.lastSafeDocument?.files.first?.hunks)
    }
    let comments = fixture.model.projectedComments(
      in: try XCTUnwrap(fixture.model.lastSafeDocument))
    XCTAssertEqual(comments.map(\.commentID), ["comment"])
    XCTAssertEqual(comments.first?.fileID, "file-1-0")
    await fixture.harness.waitUntil {
      fixture.harness.sessionFactory.sessions.first?.diffPaneUpdates.last?.diffPane?.comments
        .first?.fileID == "file-1-0"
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
    let device = DiffOpenDevice.serving(fixture.store)
    for _ in 0..<2 {
      let target = try XCTUnwrap(
        composerDiffCommentTarget(commentID: comment.id, tabID: tabID, store: fixture.store))
      let opened = await openComposerDiffComment(
        target, tabID: tabID, sourcePaneID: nil, opener: device.opener(),
        reveal: { paneID, value in
          XCTAssertEqual(value.id, comment.id)
          revealed.append(paneID)
        })
      XCTAssertEqual(opened, .opened(try XCTUnwrap(revealed.last)))
    }
    XCTAssertEqual(device.requests.count, 2)
    XCTAssertEqual(device.focused.count, 2)
    // The reveal activates the commented file itself.
    XCTAssertEqual(device.activated, [])
    XCTAssertEqual(revealed.count, 2)
    XCTAssertEqual(revealed.first, revealed.last)
    let pane = try XCTUnwrap(
      fixture.store.tabs.first?.paneContents.first(where: { $0.id == revealed.first }))
    XCTAssertEqual(pane.diffContext?.repoRoot, "/captured/repo")
    XCTAssertEqual(pane.diffContext?.selectedFile, "One.swift")
    XCTAssertEqual(pane.diffContext?.capturedSource, .uncommitted)
    XCTAssertNil(
      composerDiffCommentTarget(
        commentID: comment.id, tabID: WorkspaceTabID("other"), store: fixture.store))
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
      .uncommitted, .commit(objectID: objectID),
      .stash(ref: "stash@{0}", objectID: objectID),
    ]
    for (index, source) in sources.enumerated() {
      let context = DiffPaneContext(
        repoRoot: "/captured/repo", sourceWorkspaceID: "workspace", sourceWorkspaceTabID: tabID,
        sourcePaneContentID: "terminal", selectedFile: "New.swift", capturedSource: source)
      let comment = try ComposerSourceComment(
        id: ComposerSourceCommentID("captured-\(index)"),
        location: LocalFileLocation(path: "Old.swift", rootPath: "/captured/repo"),
        lineRange: original.lineRange, selectedText: original.selectedText, commentText: "note",
        diffSide: .old,
        diffProvenance: ComposerDiffProvenance(
          sourceKey: provenance.sourceKey, anchor: provenance.anchor,
          selectedTextDigest: provenance.selectedTextDigest, diffContext: context))
      _ = fixture.store.addComposerSourceComment(comment, for: tabID)
      var opened: PaneContentID?
      let device = DiffOpenDevice.serving(fixture.store)
      let target = try XCTUnwrap(
        composerDiffCommentTarget(commentID: comment.id, tabID: tabID, store: fixture.store))
      let first = await openComposerDiffComment(
        target, tabID: tabID, sourcePaneID: nil, opener: device.opener(),
        reveal: {
          opened = $0
          XCTAssertEqual($1.location.path, "/captured/repo/Old.swift")
        })
      XCTAssertEqual(first, .opened(try XCTUnwrap(opened)))
      XCTAssertEqual(device.requests.last?.context.capturedSource, source)
      XCTAssertEqual(device.requests.last?.context.selectedFile, "New.swift")
      _ = fixture.store.closePaneContent(try XCTUnwrap(opened), in: tabID)
      let second = await openComposerDiffComment(
        target, tabID: tabID, sourcePaneID: nil, opener: device.opener(),
        reveal: { paneID, _ in XCTAssertNotEqual(paneID, opened) })
      guard case .opened = second else { return XCTFail("Expected the pane to open, got \(second)") }
    }
  }

  private final class Publication {
    var count = 0
    var projection: WorkspaceTabComposerProjection?
  }

  func testRevealedContextCommentReloadsAlreadyOpenDiffPaneAndRestoresRange() async throws {
    try await verifyExpandedContextReveal(inFlight: false)
  }

  func testRevealedContextCommentUpgradesAnEarlierInFlightRead() async throws {
    try await verifyExpandedContextReveal(inFlight: true)
  }

  func testRevealedContextCommentUpgradesDelayedAutomaticHydration() async throws {
    try await verifyExpandedContextReveal(inFlight: false, automatic: true)
  }

  func testOrdinaryCommentRevealRetriesAfterAutomaticRender() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let comment = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let session = try XCTUnwrap(fixture.harness.sessionFactory.sessions.first)
    fixture.model.enqueueAutomaticRefresh(status: fixture.harness.statusSnapshot(repoRoot: "/captured/repo"), executionReceipt: nil)
    await fixture.harness.waitForAcquisitionCount(2)
    fixture.harness.completeNext(with: fixture.harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await fixture.harness.waitForFileAcquisitionCount(1)
    session.suspendNextRender()
    let loaded = fixture.harness.loadedFile(path: "One.swift", content: comment.selectedText)
    let refreshed = DiffFile(fileID: loaded.fileID, displayPath: loaded.displayPath, oldDisplayPath: nil,
      status: loaded.status, stats: loaded.stats, language: loaded.language, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: loaded.hunks, fallback: nil, lane: comment.diffProvenance?.lane)
    fixture.harness.completeNextFile(with: .success(refreshed))
    await session.waitUntilRenderSuspends()
    let before = session.restoredHints.count
    fixture.model.revealComposerComment(comment)
    await fixture.harness.waitUntil { fixture.model.commentRevealActivationCompleted }
    await fixture.harness.waitUntil { session.restoredHints.count > before }
    XCTAssertTrue(fixture.model.deferredFileDiffPaths.isEmpty)
    session.resumeSuspendedRender()
    await fixture.harness.waitUntil { session.restoredHints.count > before }
    XCTAssertEqual(session.restoredHints.last?.selection?.start.lineID, "loaded-line")
  }

  private func verifyExpandedContextReveal(inFlight: Bool, automatic: Bool = false) async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let original = try XCTUnwrap(fixture.model.lastSafeDocument?.files.first)
    let lines = [
      DiffLine(lineID: "change", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "line 0"),
      DiffLine(lineID: "context", kind: .context, oldLineNumber: 1, newLineNumber: 2, content: "revealed context")
    ]
    let expanded = DiffFile(fileID: original.fileID, displayPath: original.displayPath, oldDisplayPath: nil,
      status: original.status, stats: original.stats, language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "expanded", header: "@@ -1 +1,2 @@",
        oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: 2), lines: lines)],
      fallback: nil, lane: original.lane)
    let anchor = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: expanded.fileID, lineID: "context", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: expanded.fileID, lineID: "context", side: .new, offset: "revealed context".utf16.count))
    let document = try XCTUnwrap(fixture.model.lastSafeDocument)
    let expandedDocument = DiffDocument(documentID: document.documentID, sourceKey: document.sourceKey,
      generation: document.generation, files: [expanded], summary: document.summary,
      renderPolicy: document.renderPolicy, capabilities: document.capabilities)
    let selection = try XCTUnwrap(ComposerDiffSelection.resolve(anchor, in: expandedDocument, repoRoot: "/captured/repo"))
    let comment = try ComposerSourceComment(id: ComposerSourceCommentID("context-comment"),
      location: selection.location, lineRange: selection.lineRange, selectedText: selection.selectedText,
      commentText: "Context note", diffSide: .new,
      diffProvenance: ComposerDiffProvenance(sourceKey: document.sourceKey, anchor: anchor,
        selectedTextDigest: selection.selectedTextDigest, lane: expanded.lane,
        diffContext: fixture.model.context.replacingSelectedFile("One.swift"), contextLines: 23))
    if automatic {
      fixture.model.enqueueAutomaticRefresh(status: fixture.harness.statusSnapshot(repoRoot: "/captured/repo"), executionReceipt: nil)
      await fixture.harness.waitForAcquisitionCount(2)
      fixture.harness.completeNext(with: fixture.harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
      await fixture.harness.waitForFileAcquisitionCount(1)
      XCTAssertEqual(fixture.harness.fileAcquisitionRequests.last?.0.contextLines, 3)
    } else if inFlight {
      XCTAssertTrue(fixture.model.requestFileDiff(try XCTUnwrap(RepositoryRelativePath(rawValue: "One.swift")), revealContext: true))
      await fixture.harness.waitForFileAcquisitionCount(1)
      XCTAssertEqual(fixture.harness.fileAcquisitionRequests.last?.0.contextLines, 3)
    }
    _ = fixture.store.addComposerSourceComment(comment, for: fixture.store.selectedTabID)
    let session = try XCTUnwrap(fixture.harness.sessionFactory.sessions.first)
    let before = session.restoredHints.count
    fixture.model.revealComposerComment(comment)
    if inFlight { fixture.harness.completeNextFile(with: .success(original)) }
    await fixture.harness.waitForFileAcquisitionCount(inFlight || automatic ? 2 : 1)
    XCTAssertEqual(fixture.harness.fileAcquisitionRequests.last?.0.contextLines, 23)
    if automatic { fixture.harness.completeNextFile(with: .success(original)) }
    fixture.harness.completeNextFile(with: .success(expanded))
    if automatic {
      await fixture.harness.waitForFileAcquisitionCount(3)
      XCTAssertEqual(fixture.harness.fileAcquisitionRequests.last?.0.contextLines, 23)
      fixture.harness.completeNextFile(with: .success(expanded))
      await fixture.harness.waitUntil { fixture.model.automaticRefreshTask == nil }
      XCTAssertEqual(fixture.model.lastSafeDocument?.files.first?.hunks, expanded.hunks)
    }
    await fixture.harness.waitUntil { session.restoredHints.count > before }
    XCTAssertEqual(session.restoredHints.last?.selection?.start.lineID, "context")
    XCTAssertEqual(session.restoredHints.last?.selection?.start.side, .new)
  }

  func testNativeCommentSessionPreservesPaneSourceAndExpandedContext() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let file = try XCTUnwrap(fixture.model.lastSafeDocument?.files.first)
    let session = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 43))
    guard case .requestCommentChip(let intent) = fixture.intent else { return XCTFail("Missing selection") }
    let addition = await session.mutate(.add(intent.range, "Native comment"))
    XCTAssertEqual(addition, .updated)
    let comment = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    XCTAssertEqual(comment.diffProvenance?.sourceKey, fixture.model.lastSafeDocument?.sourceKey)
    XCTAssertEqual(comment.diffProvenance?.contextLines, 43)
    XCTAssertEqual(comment.diffProvenance?.diffContext?.capturedSource, fixture.model.context.capturedSource)
    let edit = await session.mutate(.update(comment.id, "Updated"))
    XCTAssertEqual(edit, .updated)
    let removal = await session.mutate(.remove(comment.id))
    XCTAssertEqual(removal, .updated)
    XCTAssertTrue(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)
  }

  func testNativeCommentSessionKeepsRefreshAuthorityButRejectsChangedDocument() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let file = try XCTUnwrap(fixture.model.lastSafeDocument?.files.first)
    let session = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 3))
    guard case .requestCommentChip(let intent) = fixture.intent else { return XCTFail("Missing selection") }
    let comment = try XCTUnwrap(session.source.comment(anchor: intent.range, text: "Retained"))
    for phase: DiffPanePresentationState in [.refreshing] {
      fixture.model.presentationState = phase
      let retained = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 3))
      XCTAssertNotNil(retained.source.project(comment))
      XCTAssertTrue(retained.canMutate)
      let addition = await retained.mutate(.add(intent.range, "While refreshing"))
      XCTAssertEqual(addition, .updated)
      let added = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
      let removal = await session.mutate(.remove(added.id))
      XCTAssertEqual(removal, .updated)
    }
    fixture.model.presentationState = .ready
    let document = try XCTUnwrap(fixture.model.lastSafeDocument)
    fixture.model.lastSafeDocument = DiffDocument(documentID: document.documentID, sourceKey: "replaced",
      generation: document.generation, files: document.files, summary: document.summary,
      renderPolicy: document.renderPolicy, capabilities: document.capabilities)
    let staleAddition = await session.mutate(.add(intent.range, "Stale"))
    XCTAssertEqual(staleAddition, .stalePreview)
    XCTAssertTrue(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)
  }

  func testPendingMutationKeepsNativeCommentsAuthoritativeUntilContentChanges() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let document = try XCTUnwrap(fixture.model.lastSafeDocument)
    let file = try XCTUnwrap(document.files.first)
    let session = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 3))
    guard case .requestCommentChip(let intent) = fixture.intent else { return XCTFail("Missing selection") }
    fixture.model.presentationState = .pending
    fixture.model.nativeMutationOperationID = GitOperationID("pending")
    let projected = fixture.model.projectedDocument(document)
    XCTAssertTrue(projected.capabilities.commentChip)
    let state = NativeDiffPaneState(paneID: fixture.identity.paneID, intentConsumer: DisabledDiffRendererIntentConsumer(), dispatch: unavailableDiffDispatch)
    try state.install(projected, identity: fixture.identity)
    XCTAssertTrue(state.canComment)
    let pending = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 3))
    XCTAssertTrue(pending.canMutate)
    let addition = await session.mutate(.add(intent.range, "During mutation"))
    XCTAssertEqual(addition, .updated)
    let comment = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let edit = await pending.mutate(.update(comment.id, "Updated during mutation"))
    XCTAssertEqual(edit, .updated)
    let removal = await pending.mutate(.remove(comment.id))
    XCTAssertEqual(removal, .updated)
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    fixture.model.lastSafeDocument = DiffDocument(documentID: document.documentID, sourceKey: "changed",
      generation: document.generation, files: document.files, summary: document.summary,
      renderPolicy: document.renderPolicy, capabilities: document.capabilities)
    let staleAddition = await pending.mutate(.add(intent.range, "Stale"))
    XCTAssertEqual(staleAddition, .stalePreview)
    state.release()
  }

  func testNativeCommentSourceIgnoresRailAndRestoreStateButPreservesCapturedSource() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let file = try XCTUnwrap(fixture.model.lastSafeDocument?.files.first)
    let before = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 23))
    fixture.model.updateContext(fixture.model.context
      .replacingFileRailState(try DiffPaneFileRailState(isVisible: false, filterText: "different"))
      .replacingRendererRestoreState(DiffPaneRendererRestoreState(values: ["focusedTarget": "other"])))
    let after = try XCTUnwrap(fixture.model.nativeCommentSession(fixture.identity, file: file, contextLines: 23))
    XCTAssertEqual(after.source, before.source)
    XCTAssertEqual(after.source.context.capturedSource, fixture.model.context.capturedSource)
  }

  func testNativeSupportRejectsAnotherPaneIdentityAndUnboundMutation() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    let support = try XCTUnwrap(fixture.model.nativeSupport(identity: fixture.identity) { _, _, _ in nil })
    XCTAssertEqual(support.context.repositoryID, fixture.model.context.repositoryID)
    XCTAssertEqual(support.context.sourcePaneContentID, fixture.model.paneContentID)
    XCTAssertFalse(support.canMutate)
    XCTAssertNotNil(support.stageOrUnstageAll())
    XCTAssertTrue(fixture.model.pendingFileOperations.isEmpty)
    let wrong = DiffRendererIdentity(requestID: fixture.identity.requestID, paneID: "other",
      documentID: fixture.identity.documentID, generation: fixture.identity.generation)
    XCTAssertNil(fixture.model.nativeSupport(identity: wrong) { _, _, _ in nil })
  }

  func testSharedOwnerEditSendsOneUpdateAndLeavesTheDraftToTheObserver() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let original = try XCTUnwrap(
      fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let owner = SharedOwnerTransport(reply: .changed)
    fixture.useSharedOwner(owner)

    let edit = DiffRendererIntent.updateCommentChip(
      DiffCommentUpdateIntent(mutationID: "shared-edit", commentID: "comment", commentText: " updated \n"))
    XCTAssertTrue(fixture.model.consumeRendererIntent(edit, identity: fixture.identity))
    await fixture.harness.waitUntil {
      fixture.model.commentMutationResult
        == DiffCommentMutationResult(mutationID: "shared-edit", succeeded: true)
    }
    let updates = await owner.updates
    XCTAssertEqual(
      updates,
      [.init(tabID: fixture.store.selectedTabID.rawValue, commentID: "comment", commentText: "updated")])
    // The owner server publishes the edit and the observer projects it; the pane never edits the draft.
    let draft = try XCTUnwrap(fixture.store.selectedTabComposerState?.composerDraft.sourceComments.first)
    XCTAssertEqual(draft, original)
  }

  func testSharedOwnerEditMapsServerErrors() async throws {
    let fixture = try await makeFixture()
    defer { fixture.close() }
    XCTAssertTrue(fixture.model.consumeRendererIntent(fixture.intent, identity: fixture.identity))
    let id = ComposerSourceCommentID("comment")
    for (reply, expected) in [
      (SharedOwnerTransport.Reply.error("not_found"), FilePreviewSourceCommentMutationResult.commentNotFound),
      (.error("invalid_request"), .invalidComment),
      (.error("internal_error"), .failed),
      (.changed, .updated),
    ] {
      let owner = SharedOwnerTransport(reply: reply)
      let result = await fixture.sharedOwner(owner).update(id, text: "edited")
      XCTAssertEqual(result, expected, "\(reply)")
    }

    // A comment removed while its editor was open reports failure to the pane.
    fixture.useSharedOwner(SharedOwnerTransport(reply: .error("not_found")))
    let edit = DiffRendererIntent.updateCommentChip(
      DiffCommentUpdateIntent(mutationID: "removed", commentID: "comment", commentText: "late"))
    XCTAssertTrue(fixture.model.consumeRendererIntent(edit, identity: fixture.identity))
    await fixture.harness.waitUntil {
      fixture.model.commentMutationResult
        == DiffCommentMutationResult(mutationID: "removed", succeeded: false)
    }
  }

  private func makeFixture() async throws -> Fixture {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    let store = WorkspaceTabStore()
    let tabID = store.selectedTabID
    let publication = Publication()
    model.commentOwner = {
      DiffPaneCommentOwner(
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
      with: GitWorkingTreeDiffSnapshot(
        repoRoot: snapshot.repoRoot, requestID: snapshot.requestID,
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
    let harness: DiffPaneRuntimeHarness
    let model: DiffPaneRuntimeModel
    let store: WorkspaceTabStore
    let identity: DiffRendererIdentity
    let intent: DiffRendererIntent
    let publication: Publication

    func sharedOwner(_ transport: SharedOwnerTransport) -> DiffPaneCommentOwner {
      let service = ServerComposerService(
        client: ServerServiceClient(transport: transport, recordFailure: { _ in }),
        identity: SharedOwnerTransport.identity)
      return DiffPaneCommentOwner(
        store: store, tabID: store.selectedTabID, shared: SharedComposerComments(service: service))
    }

    func useSharedOwner(_ transport: SharedOwnerTransport) {
      let owner = sharedOwner(transport)
      model.commentOwner = { owner }
    }

    func close() {
      model.cancel()
      harness.cancelAll()
    }
  }
}

/// Answers `composer.update` like an owner server and records what the pane sent.
private actor SharedOwnerTransport: ServerServiceTransport {
  static let identity = ServerIdentity(serverID: "owner", epoch: "process")

  enum Reply: Sendable { case changed, error(String) }

  struct Update: Equatable, Sendable {
    let tabID: String
    let commentID: String
    let commentText: String
  }

  private let reply: Reply
  private(set) var updates: [Update] = []

  init(reply: Reply) { self.reply = reply }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(outer["service"] as? [String: Any])
    XCTAssertEqual(service["method"] as? String, "composer.update")
    let payload = try XCTUnwrap(service["payload"] as? [String: Any])
    updates.append(
      Update(
        tabID: try XCTUnwrap(payload["workspaceTabID"] as? String),
        commentID: try XCTUnwrap(payload["commentID"] as? String),
        commentText: try XCTUnwrap(payload["commentText"] as? String)))
    var body: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(service["id"]), "revision": 5,
      "identity": ["serverID": Self.identity.serverID, "epoch": Self.identity.epoch],
    ]
    switch reply {
    case .changed: body["result"] = ["changed": true]
    case .error(let code): body["error"] = ["code": code, "message": code]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": body])
  }
}
