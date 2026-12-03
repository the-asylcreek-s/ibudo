import AppKit
import Combine
import IbudoCore
import IbudoDiffRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class NativeDiffPaneSessionTests: XCTestCase {
  func testSessionMountsNativeSelectableTextAndRetainsViewForProjectionUpdates() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    let document = try makeDocument()
    try await session.render(document, identity: identity())
    try await session.activateFile("file")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = session.hostView
    await layout(session.hostView)
    XCTAssertEqual(session.hostView.identifier?.rawValue, "native-diff-pane")
    XCTAssertFalse(descendants(session.hostView).contains { String(describing: type(of: $0)).contains("WKWebView") })
    let text = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(text.string.contains("new value"))
    XCTAssertTrue(text.isSelectable)
    text.setSelectedRange(NSRange(location: 0, length: 3))
    let selectedHints = await session.restoreHints()
    XCTAssertNotNil(selectedHints)
    try await session.updateDiffPane(document)
    await layout(session.hostView)
    let retained = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(retained === text)
    XCTAssertEqual(retained.selectedRange(), NSRange(location: 0, length: 3))
    await session.release()
    window.contentView = nil
  }

  func testRepeatedVisibilityDoesNotPublishOrRestartLifecycleWork() async throws {
    let document = try makeDocument()
    var reads = 0
    let provider = GitSidebarDiffProvider(statistics: { _ in reads += 1; return [:] }, file: { _, _, _ in document.files[0] })
    let support = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let recorder = NativeDiffIntentRecorder()
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    try await session.render(document, identity: identity())
    await session.state.statisticsTask?.value
    var publications = 0
    let observation = session.state.objectWillChange.sink { publications += 1 }
    let initialReads = reads
    let initialEpoch = session.state.statisticsEpoch
    for _ in 0..<50 { session.setVisible(true) }
    XCTAssertEqual(publications, 0)
    XCTAssertEqual(reads, initialReads)
    XCTAssertEqual(session.state.statisticsEpoch, initialEpoch)
    session.setVisible(false)
    XCTAssertFalse(session.state.isVisible)
    XCTAssertTrue(session.hostView.isHidden)
    XCTAssertNotEqual(session.state.statisticsEpoch, initialEpoch)
    await drain()
    let hiddenPublications = publications
    let hiddenEpoch = session.state.statisticsEpoch
    let hiddenEvents = await recorder.events.count
    for _ in 0..<50 { session.setVisible(false) }
    await drain()
    XCTAssertEqual(publications, hiddenPublications)
    XCTAssertEqual(session.state.statisticsEpoch, hiddenEpoch)
    let repeatedHiddenEvents = await recorder.events.count
    XCTAssertEqual(repeatedHiddenEvents, hiddenEvents)
    session.setVisible(true)
    await session.state.statisticsTask?.value
    XCTAssertTrue(session.state.isVisible)
    XCTAssertFalse(session.hostView.isHidden)
    XCTAssertEqual(reads, initialReads + 1)
    observation.cancel()
    await session.release()
  }

  func testRetainedPresentationKeepsCommentMarkersWithoutMutationAuthority() async throws {
    let initial = try makeDocument()
    let context = supportContext()
    let source = GitSidebarCommentSource(context: context, file: initial.files[0], remoteTarget: nil)
    let line = try XCTUnwrap(initial.files[0].hunks?.first?.lines.first)
    let commentAnchor = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: initial.files[0].fileID, lineID: line.lineID, side: .new, offset: 0),
      end: DiffLineAnchor(fileID: initial.files[0].fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    let comment = try XCTUnwrap(source.comment(anchor: commentAnchor, text: "Keep visible"))
    var mutations = 0
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in initial.files[0] })
    provider.commentSession = { _, _, _ in
      GitSidebarCommentSession(source: source) { _ in mutations += 1; return .updated }
    }
    let available = NativeDiffPaneSupport(context: context, provider: provider,
      sourceComments: [comment], canMutate: true, stageOrUnstageAll: { nil })
    var support: NativeDiffPaneSupport? = available
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    try await session.render(initial, identity: identity())
    support = nil
    for phase: DiffPaneProjectionPhase in [.pending, .refreshing] {
      try await session.updateDiffPane(makeDocument(phase: phase))
      let retained = try XCTUnwrap(session.state.presentationSupport)
      let comments = try XCTUnwrap(retained.provider.commentSession(context, initial.files[0], 3))
      XCTAssertNotNil(comments.source.project(comment))
      XCTAssertFalse(comments.canMutate)
      let removal = await comments.mutate(.remove(comment.id))
      XCTAssertEqual(removal, .stalePreview)
      XCTAssertEqual(retained.sourceComments, [comment])
    }
    XCTAssertEqual(mutations, 0)
    support = available
    try await session.updateDiffPane(initial)
    let restored = try XCTUnwrap(session.state.support?.provider.commentSession(context, initial.files[0], 3))
    XCTAssertTrue(restored.canMutate)
    XCTAssertNotNil(restored.source.project(comment))
    session.state.release()
  }

  func testAggregateStatisticsTakePrecedenceOverLoadedFileStatistics() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    try await session.render(makeDocument(), identity: identity())
    session.state.fileStatistics = ["file.swift": DiffStats(additions: 27, deletions: 13)]
    XCTAssertEqual(session.state.statistics["file.swift"], DiffStats(additions: 27, deletions: 13))
    session.state.fileStatistics = [:]
    XCTAssertEqual(session.state.statistics["file.swift"], DiffStats(additions: 1, deletions: 0))
    session.state.release()
  }

  func testRefreshRetainsMountedExpandablePresentationWithoutRetainingAuthority() async throws {
    let initial = try makeDocument()
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in initial.files[0] })
    provider.contextFile = { _, _, _, _ in initial.files[0] }
    provider.applyHunk = { _, _, _, _ in XCTFail("Stale mutation called"); return nil }
    let available = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { XCTFail("Stale bulk mutation called"); return nil })
    var support: NativeDiffPaneSupport? = available
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    try await session.render(initial, identity: identity())
    try await session.activateFile("file")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = session.hostView
    await layout(session.hostView)
    let originalText = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    support = nil
    try await session.updateDiffPane(makeDocument(phase: .refreshing))
    await layout(session.hostView)
    XCTAssertNil(session.state.support)
    XCTAssertFalse(session.state.canRead)
    let retained = try XCTUnwrap(session.state.presentationSupport)
    XCTAssertEqual(retained.context.repositoryID, available.context.repositoryID)
    XCTAssertFalse(retained.canMutate)
    XCTAssertNil(retained.provider.contextFile)
    XCTAssertNil(retained.provider.applyHunk)
    XCTAssertNil(retained.provider.commentSession(retained.context, initial.files[0], 3))
    let refreshingText = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(refreshingText === originalText, "Refresh must keep the expandable diff subtree mounted")
    try await session.render(makeDocument(generation: 2, phase: .refreshing), identity: identity(generation: 2))
    XCTAssertNotNil(session.state.presentationSupport, "Same-source render must retain layout until acceptance")
    support = available
    try await session.updateDiffPane(makeDocument(generation: 2))
    await layout(session.hostView)
    let acceptedText = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first)
    XCTAssertTrue(acceptedText === originalText)
    XCTAssertTrue(session.state.canRead)
    XCTAssertNotNil(session.state.presentationSupport?.provider.contextFile)
    await session.release()
    XCTAssertNil(session.state.presentationSupport)
    window.contentView = nil
  }

  func testLazyRequestIsCoalescedAndCarriesCurrentIdentity() async throws {
    let recorder = NativeDiffIntentRecorder()
    let support = NativeDiffPaneSupport(context: supportContext(), provider: .unavailable,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    let document = try makeDocument(unloaded: true)
    try state.install(document, identity: identity())
    state.requestPath(document.files[0].displayPath)
    state.requestPath(document.files[0].displayPath)
    await drain()
    let events = await recorder.events
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events.first?.identity, identity())
    XCTAssertEqual(events.first?.intent, .requestFileDiff(DiffFileDiffRequestIntent(path: RepositoryRelativePath(rawValue: "file.swift")!)))
  }

  func testSameIdentityUnloadedProjectionAndVisibilityRetryCancelledReads() async throws {
    let recorder = NativeDiffIntentRecorder()
    let support = NativeDiffPaneSupport(context: supportContext(), provider: .unavailable,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    let document = try makeDocument(unloaded: true)
    try state.install(document, identity: identity())
    await drain()
    let initialCount = await recorder.events.count
    XCTAssertEqual(initialCount, 1)
    // Cancellation need not publish an intermediate loading state to the renderer.
    try state.update(document)
    await drain()
    let retryCount = await recorder.events.count
    XCTAssertEqual(retryCount, 2)
    state.suspend()
    state.prepareDisplayedFiles()
    await drain()
    let reads = await recorder.events.filter {
      if case .requestFileDiff = $0.intent { return true }
      return false
    }
    XCTAssertEqual(reads.count, 3)
    XCTAssertTrue(reads.allSatisfy { $0.identity == identity() })
  }

  func testReplacementKeepsSelectionAndDoesNotScheduleAnotherActivation() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    let document = try makeDocument()
    try await session.render(document, identity: identity())
    let selection = anchor()
    try await session.restore(DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: "file", hunkID: "hunk", lineID: "new"), selection: selection))
    let activation = session.state.activation
    try await session.replaceFile(document.files[0], in: document)
    XCTAssertEqual(session.state.activation, activation)
    let hints = await session.restoreHints()
    XCTAssertEqual(hints?.selection, selection)
    try await session.activateFile("file")
    try await session.activateFile("file")
    XCTAssertEqual(session.state.activation, activation + 2)
  }

  func testStaleUpdateAndReleasedSessionRejectDelivery() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    try await session.render(makeDocument(), identity: identity())
    do {
      try await session.updateDiffPane(makeDocument(generation: 2))
      XCTFail("Old session must reject another generation")
    } catch { XCTAssertEqual(error as? DiffRendererBridgeError, .superseded) }
    await session.release()
    let releasedHints = await session.restoreHints()
    XCTAssertNil(releasedHints)
    XCTAssertEqual(session.focus(), .rejected)
    do {
      try await session.render(makeDocument(), identity: identity())
      XCTFail("Released session must not remount")
    } catch { XCTAssertEqual(error as? DiffRendererBridgeError, .superseded) }
  }

  func testViewedMarkUsesSharedFingerprintAndResetsWhenContentChanges() async throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    let document = try makeDocument()
    try state.install(document, identity: identity())
    state.toggleReviewed(document.files[0].displayPath)
    XCTAssertEqual(state.reviewedPaths, ["file.swift"])
    XCTAssertEqual(state.reviewed["file.swift"], GitSidebarDiffState.reviewFingerprint([document.files[0]]))
    try state.update(replacingFiles(document, files: [additionalFile(id: "file", unloaded: false)]))
    XCTAssertTrue(state.reviewedPaths.isEmpty)
  }

  func testBulkReviewContinuesAcrossLazyFileHydration() async throws {
    let base = try makeDocument(unloaded: true)
    let second = additionalFile(id: "second", unloaded: true)
    let loadedFirst = try makeDocument().files[0]
    let loadedSecond = additionalFile(id: "second", unloaded: false)
    let started = expectation(description: "First review read started")
    var pending: CheckedContinuation<DiffFile, Never>?
    var reads: [String] = []
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, path, _ in
      reads.append(path.rawValue)
      if path.rawValue == loadedFirst.displayPath {
        return await withCheckedContinuation { pending = $0; started.fulfill() }
      }
      return loadedSecond
    })
    let context = supportContext(files: [GitChangedFile(path: "file.swift"), GitChangedFile(path: "second.swift")])
    let support = NativeDiffPaneSupport(context: context, provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    try state.install(replacingFiles(base, files: [base.files[0], second]), identity: identity())
    state.toggleAllReviewed()
    await fulfillment(of: [started], timeout: 2)
    try state.update(replacingFiles(base, files: [loadedFirst, second]))
    XCTAssertTrue(state.isMarkingAllReviewed, "Lazy hydration must not cancel the bulk action")
    pending?.resume(returning: loadedFirst)
    await state.reviewTask?.value
    XCTAssertEqual(reads, [loadedFirst.displayPath, loadedSecond.displayPath])
    XCTAssertEqual(state.reviewedPaths, [loadedFirst.displayPath, loadedSecond.displayPath])
    XCTAssertFalse(state.isMarkingAllReviewed)
  }

  func testEmptyDocumentSkipsStatisticsAndClearsPriorFailure() async throws {
    var reads = 0
    let provider = GitSidebarDiffProvider(statistics: { _ in
      reads += 1
      throw NSError(domain: "StatisticsFixture", code: 1)
    }, file: { _, _, _ in throw CancellationError() })
    let support = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    let document = try makeDocument()
    try state.install(document, identity: identity())
    await state.statisticsTask?.value
    XCTAssertTrue(state.statisticsFailed)
    XCTAssertFalse(state.hasMissingStatistics, "Loaded file counts make the warning unnecessary")
    XCTAssertEqual(reads, 1)
    try state.update(replacingFiles(document, files: []))
    XCTAssertFalse(state.statisticsFailed)
    XCTAssertTrue(state.fileStatistics.isEmpty)
    XCTAssertNil(state.statisticsTask)
    try state.install(replacingFiles(makeDocument(generation: 2), files: []), identity: identity(generation: 2))
    await drain()
    XCTAssertEqual(reads, 1, "Clean panes have no file counts to acquire")
    XCTAssertFalse(state.statisticsFailed)
  }

  func testUnacceptedProjectionDefersReadsUntilAcceptedRefreshingSupportArrives() async throws {
    var statisticsReads = 0
    let recorder = NativeDiffIntentRecorder()
    let provider = GitSidebarDiffProvider(statistics: { _ in statisticsReads += 1; return [:] },
      file: { _, _, _ in throw CancellationError() })
    let support = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    var acceptedSupport: NativeDiffPaneSupport?
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in acceptedSupport })
    defer { state.release() }
    try state.install(makeDocument(unloaded: true, phase: .refreshing), identity: identity())
    try state.activate("file")
    await state.statisticsTask?.value
    await drain()
    XCTAssertEqual(statisticsReads, 0)
    let premature = await recorder.events
    XCTAssertTrue(premature.isEmpty, "Activation must not latch a request before acceptance")
    acceptedSupport = support
    try state.update(makeDocument(unloaded: true, phase: .refreshing))
    await state.statisticsTask?.value
    await drain()
    XCTAssertEqual(statisticsReads, 1)
    let accepted = await recorder.events
    XCTAssertEqual(accepted.count, 1)
  }

  func testCancelledStatisticsRecoverOnSameIdentityUpdate() async throws {
    var reads = 0
    let provider = GitSidebarDiffProvider(statistics: { _ in
      reads += 1
      if reads == 1 { throw CancellationError() }
      return ["file.swift": DiffStats(additions: 7, deletions: 2)]
    }, file: { _, _, _ in throw CancellationError() })
    let support = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    try state.install(makeDocument(unloaded: true), identity: identity())
    await state.statisticsTask?.value
    XCTAssertFalse(state.statisticsFailed, "Cancellation is not an acquisition failure")
    try state.update(makeDocument(unloaded: true))
    await state.statisticsTask?.value
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(state.fileStatistics["file.swift"]?.additions, 7)
    try state.update(makeDocument(unloaded: true))
    await state.statisticsTask?.value
    XCTAssertEqual(reads, 2, "A successful read remains coalesced")
  }

  func testFailedReviewValidationRetainsMarkUntilContentCanBeCompared() async throws {
    let provider = GitSidebarDiffProvider(statistics: { _ in [:] },
      file: { _, _, _ in throw NSError(domain: "ReviewFixture", code: 1) })
    let support = NativeDiffPaneSupport(context: supportContext(), provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in support })
    let original = try makeDocument()
    try state.install(original, identity: identity())
    state.toggleReviewed(original.files[0].displayPath)
    try state.install(makeDocument(generation: 2, unloaded: true), identity: identity(generation: 2))
    await state.reviewTask?.value
    XCTAssertEqual(state.reviewedPaths, ["file.swift"], "A failed read is not evidence the content changed")
    let refreshed = try makeDocument(generation: 2)
    try state.update(replacingFiles(refreshed, files: [additionalFile(id: "file", unloaded: false)]))
    XCTAssertTrue(state.reviewedPaths.isEmpty, "An acquired changed fingerprint clears the mark")
  }

  func testSupportIsResolvedFreshAndFilterActionsAreLocal() async throws {
    let recorder = NativeDiffIntentRecorder()
    var resolved: [DiffRendererIdentity] = []
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: {
      resolved.append($0)
      return nil
    })
    try state.install(makeDocument(), identity: identity())
    try state.update(makeDocument())
    try state.install(makeDocument(generation: 2), identity: identity(generation: 2))
    XCTAssertEqual(resolved, [identity(), identity(), identity(generation: 2)])
    state.changeFilter("swift")
    XCTAssertEqual(state.filterText, "swift")
    state.selectFile(RepositoryRelativePath(rawValue: "file.swift")!)
    await drain()
    let intents = await recorder.events.map(\.intent)
    XCTAssertTrue(intents.contains { if case .selectFile(let selection) = $0 { return selection.origin == .tree }; return false })
  }

  func testCommentPopoverKeyOwnershipExcludesOtherHiddenAndReleasedPanes() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    try await session.render(makeDocument(), identity: identity())
    let editorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let editor = NSTextView()
    editorWindow.contentView = editor
    XCTAssertTrue(editorWindow.makeFirstResponder(editor))
    func event(in window: NSWindow) throws -> NSEvent {
      try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c",
        charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
    }
    session.state.commentEditorChanged(editorWindow)
    XCTAssertTrue(session.ownsCommentEditorKeyEquivalent(try event(in: editorWindow)))
    XCTAssertFalse(session.ownsCommentEditorKeyEquivalent(try event(in: otherWindow)))
    session.setVisible(false)
    XCTAssertFalse(session.ownsCommentEditorKeyEquivalent(try event(in: editorWindow)))
    session.setVisible(true)
    session.state.commentEditorChanged(editorWindow)
    await session.release()
    XCTAssertFalse(session.ownsCommentEditorKeyEquivalent(try event(in: editorWindow)))
    editorWindow.contentView = nil
  }

  func testUnrelatedFileHydrationRetainsMountedSelection() async throws {
    let session = NativeDiffPaneSession(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    let base = try makeDocument()
    let unloaded = additionalFile(id: "second", unloaded: true)
    let document = replacingFiles(base, files: base.files + [unloaded])
    try await session.render(document, identity: identity())
    try await session.activateFile("file")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = session.hostView
    await layout(session.hostView)
    let first = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first { $0.string.contains("new value") })
    first.setSelectedRange(NSRange(location: 0, length: 3))
    let before = await session.restoreHints()
    let activation = session.state.activation
    let loaded = additionalFile(id: "second", unloaded: false)
    try await session.replaceFile(loaded, in: replacingFiles(base, files: base.files + [loaded]))
    await layout(session.hostView)
    let retained = try XCTUnwrap(descendants(session.hostView).compactMap { $0 as? GitSidebarDiffTextView }.first { $0.string.contains("new value") })
    XCTAssertTrue(retained === first)
    XCTAssertEqual(retained.selectedRange(), NSRange(location: 0, length: 3))
    let after = await session.restoreHints()
    XCTAssertEqual(after, before, "Hydrating another file must not reset the actual selection")
    XCTAssertEqual(session.state.activation, activation)
    XCTAssertNil(session.state.pendingScrollTarget)
    await session.release()
    window.contentView = nil
  }

  func testCollapsedFilesPrepareDiffsWithoutExpandingAndLargeListsStayBounded() async throws {
    let recorder = NativeDiffIntentRecorder()
    let support = NativeDiffPaneSupport(context: supportContext(), provider: .unavailable,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    let base = try makeDocument()
    let files = (0..<3).map { additionalFile(id: "prepared-\($0)", unloaded: true) }
    try state.install(replacingFiles(base, files: files), identity: identity())
    await drain()
    XCTAssertTrue(state.expanded.isEmpty)
    let events = await recorder.events
    XCTAssertEqual(Set(events.compactMap { event -> String? in
      if case .requestFileDiff(let request) = event.intent { return request.path.rawValue }
      return nil
    }), Set(files.map(\.displayPath)))
    try state.update(replacingFiles(base, files: files.map { additionalFile(id: $0.fileID, unloaded: false) }))
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertTrue(state.document!.files.allSatisfy { state.canMarkReviewed($0.displayPath) })
    state.prepareDisplayedFiles()
    await drain()
    let preparedCount = await recorder.events.count
    XCTAssertEqual(preparedCount, 3)
    let large = (0..<(GitSidebarDiffState.multiFileLimit + 1)).map { additionalFile(id: "large-\($0)", unloaded: true) }
    try state.install(replacingFiles(makeDocument(generation: 2), files: large), identity: identity(generation: 2))
    await drain()
    let largeEvents = await recorder.events.filter { $0.identity.generation == 2 }
    XCTAssertEqual(largeEvents.count, 1)
    XCTAssertEqual(largeEvents.first?.intent, .requestFileDiff(DiffFileDiffRequestIntent(
      path: RepositoryRelativePath(rawValue: large[0].displayPath)!)))
  }

  func testLargeDiffMountsOnlySelectedFile() async throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    let base = try makeDocument()
    let files = (0..<(GitSidebarDiffState.multiFileLimit + 1)).map { additionalFile(id: "file-\($0)", unloaded: true) }
    try state.install(replacingFiles(base, files: files), identity: identity())
    XCTAssertEqual(state.displayedPaths, ["file-0.swift"])
    XCTAssertEqual(state.expanded.count, 1)
    try state.activate("file-24")
    XCTAssertEqual(state.displayedPaths, ["file-24.swift"])
  }

  func testHeaderTogglePersistsSelectionWithoutReopeningCollapsedFile() async throws {
    let recorder = NativeDiffIntentRecorder()
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch)
    defer { state.release() }
    let document = try makeDocument()
    try state.install(document, identity: identity())
    let file = try XCTUnwrap(document.files.first)
    state.toggle(file.displayPath)
    XCTAssertEqual(state.expanded, [file.displayPath])
    state.toggle(file.displayPath)
    XCTAssertTrue(state.expanded.isEmpty)
    XCTAssertNil(state.hints.focusedTarget)
    try state.update(document)
    XCTAssertTrue(state.expanded.isEmpty, "Selection projection must not reopen a collapsed header")
    await drain()
    let selections = await recorder.events.compactMap { event -> DiffFileSelectionIntent? in
      if case .selectFile(let selection) = event.intent { return selection }
      return nil
    }
    XCTAssertEqual(selections.count, 2)
    XCTAssertTrue(selections.allSatisfy { $0.origin == .native && $0.path.rawValue == file.displayPath })
    XCTAssertLessThan(try XCTUnwrap(selections.first?.revision), try XCTUnwrap(selections.last?.revision))
  }

  func testLargeDiffSelectionAndRestoreKeepOnlyDisplayedFileExpanded() throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    defer { state.release() }
    let files = (0..<(GitSidebarDiffState.multiFileLimit + 1)).map { additionalFile(id: "file-\($0)", unloaded: false) }
    try state.install(replacingFiles(makeDocument(), files: files), identity: identity())
    try state.activate(files[24].fileID)
    XCTAssertEqual(state.expanded, [files[24].displayPath])
    state.selectFile(try XCTUnwrap(RepositoryRelativePath(rawValue: files[12].displayPath)))
    XCTAssertEqual(state.expanded, [files[12].displayPath])
    state.restore(DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: files[3].fileID, hunkID: nil, lineID: nil), selection: nil))
    XCTAssertEqual(state.expanded, [files[3].displayPath])
    XCTAssertEqual(state.displayedPaths, [files[3].displayPath])
  }

  func testLargeDiffRefreshPreservesCollapsedSelectionUntilAnotherFileIsActivated() throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    defer { state.release() }
    let files = (0..<(GitSidebarDiffState.multiFileLimit + 1)).map { additionalFile(id: "file-\($0)", unloaded: false) }
    try state.install(replacingFiles(makeDocument(), files: files), identity: identity())
    state.toggleAllExpanded()
    XCTAssertTrue(state.expanded.isEmpty)
    try state.install(replacingFiles(makeDocument(generation: 2), files: files), identity: identity(generation: 2))
    XCTAssertTrue(state.expanded.isEmpty, "Refresh must preserve Collapse All in selected-file mode")
    try state.activate(files[4].fileID)
    XCTAssertEqual(state.expanded, [files[4].displayPath])
    state.toggle(files[4].displayPath)
    try state.install(replacingFiles(makeDocument(generation: 3), files: files), identity: identity(generation: 3))
    XCTAssertTrue(state.expanded.isEmpty, "Refresh must preserve an individually collapsed selected header")
    XCTAssertEqual(state.displayedPaths, [files[4].displayPath])
  }

  func testFilterProjectionPreservesWhitespaceWhileTypingMultipleWords() throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    defer { state.release() }
    try state.install(makeDocument(), identity: identity())
    state.changeFilter("source ")
    try state.update(makeDocument(filterText: "source"))
    XCTAssertEqual(state.filterText, "source ")
    state.changeFilter(state.filterText + "test ")
    try state.update(makeDocument(filterText: "source test"))
    XCTAssertEqual(state.filterText, "source test ")
    try state.update(makeDocument(filterText: "external"))
    XCTAssertEqual(state.filterText, "external")
  }

  func testNativeFilesAndRowsUseSidebarPathOrdering() throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    defer { state.release() }
    let files = ["z", "a", "m"].map { additionalFile(id: $0, unloaded: false) }
    try state.install(replacingFiles(makeDocument(), files: files), identity: identity())
    XCTAssertEqual(state.displayedPaths, ["a.swift", "m.swift", "z.swift"])
    XCTAssertEqual(state.rows.map(\.path), ["a.swift", "m.swift", "z.swift"])
  }

  func testConflictDisablesBulkStageButKeepsSafeIndividualAction() throws {
    var context = supportContext(files: [GitChangedFile(path: "file.swift"),
      GitChangedFile(path: "conflict.swift", status: .conflicted)])
    var provider = GitSidebarDiffProvider.unavailable
    provider.revert = { _, _ in nil }
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in NativeDiffPaneSupport(context: context, provider: provider,
        sourceComments: [], canMutate: true, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    let document = try makeDocument(stageActionID: DiffOpaqueActionID("stage-safe"))
    try state.install(document, identity: identity())
    XCTAssertFalse(state.canStageOrUnstageAll)
    XCTAssertFalse(state.canRevertFiles)
    XCTAssertNotNil(state.checkboxAction(for: try XCTUnwrap(state.rows.first)))
    context = supportContext(files: [GitChangedFile(path: "file.swift")])
    try state.update(document)
    XCTAssertTrue(state.canStageOrUnstageAll)
    XCTAssertTrue(state.canRevertFiles)
  }

  func testEmptyStateDistinguishesUncommittedFromCleanRepository() throws {
    var context = supportContext(files: [GitChangedFile(path: "staged.swift", stagedState: .modified, unstagedState: .none)])
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in NativeDiffPaneSupport(context: context, provider: .unavailable,
        sourceComments: [], canMutate: false, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    try state.install(replacingFiles(makeDocument(phase: .clean), files: []), identity: identity())
    XCTAssertEqual(state.emptyStateTitle, "No uncommitted changes")
    context = supportContext(files: [])
    try state.update(replacingFiles(makeDocument(phase: .clean), files: []))
    XCTAssertEqual(state.emptyStateTitle, "Working tree is clean")
  }

  func testIgnoredFileDoesNotKeepStageAllOrRevertAfterEverythingIsStaged() throws {
    let context = supportContext(files: [
      GitChangedFile(path: "file.swift", stagedState: .modified, unstagedState: .none, bucket: .staged),
      GitChangedFile(path: "build.log", status: .ignored, unstagedState: .ignored, bucket: .ignored)])
    var provider = GitSidebarDiffProvider.unavailable
    provider.revert = { _, _ in nil }
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in NativeDiffPaneSupport(context: context, provider: provider,
        sourceComments: [], canMutate: true, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    try state.install(makeDocument(), identity: identity())
    XCTAssertEqual([state.stagesAll, state.canStageOrUnstageAll, state.canRevertFiles], [false, true, false])
  }

  func testPartiallyStagedPathIsOneRowWithStagedLaneFirst() throws {
    let context = supportContext(files: [GitChangedFile(path: "file.swift", stagedState: .modified,
      unstagedState: .modified, bucket: .partiallyStaged)])
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in NativeDiffPaneSupport(context: context, provider: .unavailable,
        sourceComments: [], canMutate: true, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    let unstaged = try makeDocument().files[0]
    let staged = DiffFile(fileID: "staged-file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 2, deletions: 1), language: "swift", isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: unstaged.hunks, fallback: nil, lane: .staged)
    try state.install(replacingFiles(makeDocument(), files: [unstaged, staged]), identity: identity())
    XCTAssertEqual(state.orderedPaths, ["file.swift"])
    XCTAssertEqual(state.files(at: "file.swift").map(\.lane), [.staged, .unstaged])
    XCTAssertEqual(state.rows.map(\.path), ["file.swift"])
    XCTAssertEqual(state.statistics["file.swift"], DiffStats(additions: 3, deletions: 1))
    state.toggleReviewed("file.swift")
    XCTAssertEqual(state.reviewed["file.swift"], GitSidebarDiffState.reviewFingerprint([staged, unstaged]))
  }

  func testFailedFileRetriesOnlyOnExplicitRequestOrReopen() async throws {
    let recorder = NativeDiffIntentRecorder()
    let support = NativeDiffPaneSupport(context: supportContext(), provider: .unavailable,
      sourceComments: [], canMutate: false, stageOrUnstageAll: { nil })
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    defer { state.release() }
    let failed = DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: nil,
      fallback: .unavailable(reason: "git_diff_file_acquisition_failed"))
    let document = replacingFiles(try makeDocument(), files: [failed])
    try state.install(document, identity: identity())
    try state.update(document)
    state.requestPath(failed.displayPath)
    await drain()
    var reads = await recorder.events.filter { if case .requestFileDiff = $0.intent { return true }; return false }
    XCTAssertTrue(reads.isEmpty, "Installing or updating a failure must not create a retry loop")
    state.requestPath(failed.displayPath, retry: true)
    state.requestPath(failed.displayPath, retry: true)
    await drain()
    reads = await recorder.events.filter { if case .requestFileDiff = $0.intent { return true }; return false }
    XCTAssertEqual(reads.count, 1, "Repeated explicit retry joins the current read")
    state.toggle(failed.displayPath)
    state.toggle(failed.displayPath)
    XCTAssertTrue(state.expanded.isEmpty)
    try state.update(document)
    state.toggle(failed.displayPath)
    await drain()
    reads = await recorder.events.filter { if case .requestFileDiff = $0.intent { return true }; return false }
    XCTAssertEqual(reads.count, 2, "Reopening retries the last failed acquisition")
  }

  func testCollapsedSelectionSurvivesHandlePreserveSessionRenderAndExplicitRevealStillOpens() async throws {
    let factory = CapturingNativeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "pane", sessionFactory: factory)
    let files = (0..<(GitSidebarDiffState.multiFileLimit + 1)).map { additionalFile(id: "file-\($0)", unloaded: false) }
    try await handle.render(replacingFiles(makeDocument(), files: files), requestID: "request-1")
    let session = try XCTUnwrap(factory.session)
    try await handle.activateFile(files[4].fileID)
    session.state.toggle(files[4].displayPath)
    XCTAssertEqual(session.state.displayedPaths.first, files[4].displayPath,
      "Local selection stays visible before the rail intent roundtrip")
    try await handle.render(replacingFiles(makeDocument(generation: 2), files: files), requestID: "request-2")
    XCTAssertTrue(session.state.expanded.isEmpty)
    XCTAssertEqual(session.state.displayedPaths.first, files[4].displayPath)
    try await handle.activateFile(files[4].fileID)
    session.state.toggleAllExpanded()
    try await handle.render(replacingFiles(makeDocument(generation: 3), files: files), requestID: "request-3")
    XCTAssertTrue(session.state.expanded.isEmpty, "Collapse All must also clear restoration focus")
    try await session.restore(DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(
      fileID: files[4].fileID, hunkID: "file-4-hunk", lineID: "file-4-line"), selection: nil))
    XCTAssertEqual(session.state.expanded, [files[4].displayPath], "Explicit line reveal still opens the target")
    await handle.release()
  }

  func testCapturedConnectionBadgeRemainsAvailableBeforeSupportAndWhenOffline() async throws {
    let factory = NativeDiffPaneSessionFactory(intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch,
      supportProvider: { _ in nil }, connectionProvider: { paneID in
        XCTAssertEqual(paneID, "pane")
        return ("mini", "mini\n/srv/project")
      })
    let session = try XCTUnwrap(factory.makeSession(paneID: "pane") as? NativeDiffPaneSession)
    try await session.render(makeDocument(phase: .loading), identity: identity())
    XCTAssertNil(session.state.support)
    XCTAssertEqual(session.state.connectionMetadata?.label, "mini")
    try await session.updateDiffPane(makeDocument(phase: .unavailable))
    XCTAssertEqual(session.state.connectionMetadata?.tooltip, "mini\n/srv/project")
    await session.release()
  }

  func testTextRebuildDoesNotPublishProgrammaticSelection() {
    let view = GitSidebarDiffTextView()
    view.configureComments(fileID: "file", comments: [], allowsComments: false, onComment: { _ in })
    var selections: [DiffSelectionAnchor?] = []
    view.onNativeSelection = { selections.append($0) }
    view.update(hunks: additionalFile(id: "file", unloaded: false).hunks!)
    XCTAssertTrue(selections.isEmpty)
    view.setSelectedRange(NSRange(location: 0, length: 3))
    XCTAssertFalse(selections.isEmpty)
    view.setSelectedRange(NSRange(location: 2, length: 0))
    let caret = selections.last.flatMap { $0 }
    XCTAssertEqual(caret?.start.offset, 2)
    XCTAssertEqual(caret?.end.offset, 2)
    selections.removeAll()
    view.update(hunks: additionalFile(id: "changed", unloaded: false).hunks!)
    XCTAssertTrue(selections.isEmpty)
  }

  func testCrossHunkRestoreClipsEachNativeSelectionAndRevealsStartHunk() async throws {
    let first = additionalFile(id: "first", unloaded: false).hunks![0]
    let last = additionalFile(id: "last", unloaded: false).hunks![0]
    let file = DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 2, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [first, last], fallback: nil)
    let selection = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file", lineID: "first-line", side: .new, offset: 2),
      end: DiffLineAnchor(fileID: "file", lineID: "last-line", side: .new, offset: 4))
    let firstPart = try XCTUnwrap(NativeDiffSelection.clipped(selection, to: first, in: file))
    let lastPart = try XCTUnwrap(NativeDiffSelection.clipped(selection, to: last, in: file))
    XCTAssertEqual(firstPart.start, selection.start)
    XCTAssertEqual(firstPart.end.offset, first.lines[0].content.utf16.count)
    XCTAssertEqual(lastPart.start.offset, 0)
    XCTAssertEqual(lastPart.end, selection.end)
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    try state.install(replacingFiles(makeDocument(), files: [file]), identity: identity())
    state.restore(DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(fileID: "file", hunkID: nil, lineID: "first-line"), selection: selection))
    XCTAssertEqual(state.pendingScrollTarget, first.hunkID)
    XCTAssertEqual(state.hints.selection, selection)
  }

  func testFocusedLineWithoutSelectionResolvesToOwningHunk() async throws {
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    try state.install(makeDocument(), identity: identity())
    state.restore(DiffRestoreHints(focusedTarget: DiffFocusedTargetAnchor(fileID: "file", hunkID: nil, lineID: "new"), selection: nil))
    XCTAssertEqual(state.pendingScrollTarget, "hunk")
    XCTAssertNil(state.hints.selection)
  }

  func testConflictQueueUsesFreshSupportAfterFirstChoiceRefreshesRenderer() async throws {
    let text = "<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n<<<<<<< current\nc\n=======\nd\n>>>>>>> incoming\n"
    let original = try conflictSnapshot(text)
    let context = supportContext(files: [GitChangedFile(path: "file.swift", status: .conflicted)])
    var support: NativeDiffPaneSupport?
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    defer { state.release() }
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in original.diff })
    provider.conflictFile = { _, _ in GitSidebarConflictPresentation(snapshot: original, canUndo: false) }
    let started = expectation(description: "first choice started")
    let finished = expectation(description: "second choice completed")
    var release: CheckedContinuation<Void, Never>?
    var calls = 0
    provider.conflictAction = { _, snapshot, action in
      calls += 1
      guard case .accept(let regionID, let choice) = action else { throw CancellationError() }
      if calls == 1 { await withCheckedContinuation { release = $0; started.fulfill() } }
      let result = try self.conflictSnapshot(String(decoding: snapshot.document.replacing(regionID: regionID, with: choice), as: UTF8.self))
      if calls == 1 {
        var fresh = provider
        fresh.conflictAction = { _, snapshot, action in
          guard case .accept(let regionID, let choice) = action else { throw CancellationError() }
          let resolved = try self.conflictSnapshot(String(decoding: snapshot.document.replacing(regionID: regionID, with: choice), as: UTF8.self))
          finished.fulfill()
          return GitSidebarConflictPresentation(snapshot: resolved, canUndo: true)
        }
        support = NativeDiffPaneSupport(context: context, provider: fresh, sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
        try state.install(self.replacingFiles(self.makeDocument(generation: 2), files: [result.diff]), identity: self.identity(generation: 2))
        await state.prepareConflicts()
      }
      return GitSidebarConflictPresentation(snapshot: result, canUndo: true)
    }
    support = NativeDiffPaneSupport(context: context, provider: provider, sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    try state.install(replacingFiles(makeDocument(), files: [original.diff]), identity: identity())
    await state.prepareConflicts()
    XCTAssertNotNil(state.conflictPreview.conflicts["file.swift"])
    XCTAssertTrue(state.canMarkReviewed(original.diff.displayPath))
    state.toggleReviewed(original.diff.displayPath)
    XCTAssertTrue(state.reviewedPaths.contains("file.swift"))
    state.performConflict(.accept(regionID: original.document.regions[0].id, choice: .current), path: "file.swift")
    await fulfillment(of: [started], timeout: 2)
    state.performConflict(.accept(regionID: original.document.regions[1].id, choice: .incoming), path: "file.swift")
    release?.resume()
    await fulfillment(of: [finished], timeout: 2)
    await drain()
    XCTAssertTrue(state.conflictPreview.conflictBusy.isEmpty)
    XCTAssertTrue(state.conflictPreview.conflicts["file.swift"]?.snapshot.document.regions.isEmpty == true)
    XCTAssertFalse(state.reviewedPaths.contains("file.swift"))
  }

  func testConflictRefreshRevalidatesCachedContentAndRetainsItWhileReading() async throws {
    for count in [1, GitSidebarDiffState.multiFileLimit + 1] {
      let resolved = try conflictSnapshot("resolved\n")
      let changed = try conflictSnapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n")
      let files = [resolved.diff] + (1..<count).map { additionalFile(id: "z-\($0)", unloaded: false) }
      var context = supportContext(files: files.map {
        GitChangedFile(path: $0.displayPath, status: $0.status == .unmerged ? .conflicted : .modified)
      })
      var reads = 0
      let reading = expectation(description: "refresh reads conflict for \(count) files")
      var release: CheckedContinuation<GitSidebarConflictPresentation, Never>?
      var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in resolved.diff })
      provider.conflictFile = { _, _ in
        reads += 1
        if reads == 1 { return GitSidebarConflictPresentation(snapshot: resolved, canUndo: true) }
        return await withCheckedContinuation { release = $0; reading.fulfill() }
      }
      var support = NativeDiffPaneSupport(context: context, provider: provider,
        sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
      let state = NativeDiffPaneState(paneID: "pane", intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
      try state.install(replacingFiles(makeDocument(), files: files), identity: identity())
      await state.prepareConflicts()
      XCTAssertTrue(state.conflictPreview.conflicts["file.swift"]?.canStage == true)
      let oldKey = state.conflictLoadKey
      context = supportContext(files: context.snapshot?.workingTree.changedFiles, generation: 2)
      support = NativeDiffPaneSupport(context: context, provider: provider,
        sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
      try state.install(replacingFiles(makeDocument(generation: 2), files: files), identity: identity(generation: 2))
      XCTAssertNotEqual(state.conflictLoadKey, oldKey)
      let refresh = Task { await state.prepareConflicts() }
      await fulfillment(of: [reading], timeout: 2)
      XCTAssertEqual(state.conflictPreview.conflicts["file.swift"]?.snapshot, resolved)
      release?.resume(returning: GitSidebarConflictPresentation(snapshot: changed, canUndo: false))
      await refresh.value
      XCTAssertEqual(reads, 2)
      XCTAssertEqual(state.conflictPreview.conflicts["file.swift"]?.snapshot, changed)
      XCTAssertTrue(state.conflictPreview.conflicts["file.swift"]?.canStage == false)
      state.release()
    }
  }

  func testConflictChoiceDoesNotDisableUnrelatedFileCheckbox() async throws {
    let conflict = try conflictSnapshot("<<<<<<< current\na\n=======\nb\n>>>>>>> incoming\n", path: "conflict.swift")
    let actionID = try XCTUnwrap(DiffOpaqueActionID(rawValue: "stage-normal"))
    let document = try makeDocument(stageActionID: actionID)
    let context = supportContext(files: [GitChangedFile(path: "conflict.swift", status: .conflicted),
      GitChangedFile(path: "file.swift", status: .modified)])
    let started = expectation(description: "conflict choice running")
    var release: CheckedContinuation<GitSidebarConflictPresentation?, Never>?
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in document.files[0] })
    provider.conflictFile = { _, _ in GitSidebarConflictPresentation(snapshot: conflict, canUndo: false) }
    provider.conflictAction = { _, _, _ in await withCheckedContinuation { release = $0; started.fulfill() } }
    var support = NativeDiffPaneSupport(context: context, provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    let recorder = NativeDiffIntentRecorder()
    let state = NativeDiffPaneState(paneID: "pane", intentConsumer: recorder, dispatch: unavailableDiffDispatch, supportProvider: { _ in support })
    try state.install(replacingFiles(document, files: document.files + [conflict.diff]), identity: identity())
    await state.prepareConflicts()
    state.performConflict(.accept(regionID: conflict.document.regions[0].id, choice: .current), path: "conflict.swift")
    await fulfillment(of: [started], timeout: 2)
    XCTAssertTrue(state.conflictPreview.conflictBusy.contains("conflict.swift"))
    support = NativeDiffPaneSupport(context: context, provider: provider,
      sourceComments: [], canMutate: true, stageOrUnstageAll: { nil })
    try state.update(replacingFiles(document, files: document.files + [conflict.diff]))
    let row = try XCTUnwrap(state.rows.first { $0.path == "file.swift" })
    XCTAssertTrue(row.canStage)
    let stage = try XCTUnwrap(state.checkboxAction(for: row))
    stage()
    await drain()
    let actions = await recorder.events.filter { $0.intent == .invokeFileAction(DiffFileActionIntent(actionID: actionID)) }
    XCTAssertEqual(actions.count, 1)
    release?.resume(returning: GitSidebarConflictPresentation(snapshot: conflict, canUndo: true))
    await drain()
    state.release()
  }

  private func conflictSnapshot(_ text: String, path: String = "file.swift") throws -> GitConflictFileSnapshot {
    let data = Data(text.utf8)
    let lines = text.split(separator: "\n").enumerated().map { index, line in
      DiffLine(lineID: "\(index)", kind: .context, oldLineNumber: index + 1, newLineNumber: index + 1, content: String(line))
    }
    let file = DiffFile(fileID: path, displayPath: path, oldDisplayPath: nil, status: .unmerged,
      stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "conflict", header: "",
        oldRange: DiffRange(start: 1, count: lines.count), newRange: DiffRange(start: 1, count: lines.count), lines: lines)], fallback: nil)
    return GitConflictFileSnapshot(repositoryID: GitRepositoryID(root: "/test"), path: path,
      document: try GitConflictDocument.parse(data), markerWidth: 7, indexState: Data(), operationIdentity: Data(),
      fileIdentity: data, currentLabel: "current", incomingLabel: "incoming", diff: file)
  }

  private func additionalFile(id: String, unloaded: Bool) -> DiffFile {
    DiffFile(fileID: id, displayPath: "\(id).swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: unloaded ? nil : [DiffHunk(hunkID: "\(id)-hunk", header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "\(id)-line", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "Loaded \(id)")])],
      fallback: nil, lane: .unstaged, loadState: unloaded ? .unloaded : nil)
  }

  private func supportContext(files: [GitChangedFile]? = nil, generation: Int = 1) -> GitFocusedRepoContext {
    let snapshot = files.map { GitRepositorySnapshot(repositoryID: GitRepositoryID(root: "/test"), displayName: "test",
      branch: GitBranchSnapshot(currentName: "main"), workingTree: GitWorkingTreeSnapshot(changedFiles: $0),
      recentHistory: [], stashes: [], availability: GitRepositoryAvailability(state: .available)) }
    return GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab",
      sourcePaneContentID: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
      localCWD: "/test", cwdSource: .shellReported, terminalProviderGeneration: 1,
      repositoryID: GitRepositoryID(root: "/test"), repoRoot: "/test", pathKind: .directory,
      snapshot: snapshot, resolvedAt: Date(timeIntervalSince1970: 1),
      requestID: GitRequestID("request"), contextGeneration: generation)
  }

  private func replacingFiles(_ document: DiffDocument, files: [DiffFile]) -> DiffDocument {
    DiffDocument(documentID: document.documentID, sourceKey: document.sourceKey, generation: document.generation,
      files: files, summary: document.summary, renderPolicy: document.renderPolicy, capabilities: document.capabilities,
      fileRail: document.fileRail, diffPane: document.diffPane)
  }

  private func layout(_ view: NSView) async {
    for _ in 0..<5 {
      view.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  private func drain() async {
    for _ in 0..<10 { await Task.yield() }
  }

  private func descendants(_ view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants($0) }
  }

  private func identity(generation: Int = 1) -> DiffRendererIdentity {
    DiffRendererIdentity(requestID: "request-\(generation)", paneID: "pane", documentID: "document", generation: generation)
  }

  private func anchor() -> DiffSelectionAnchor {
    DiffSelectionAnchor(start: DiffLineAnchor(fileID: "file", lineID: "new", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: "file", lineID: "new", side: .new, offset: 3))
  }

  private func makeDocument(generation: Int = 1, unloaded: Bool = false, phase: DiffPaneProjectionPhase = .ready, result: DiffCommentMutationResult? = nil, selectedPath: String? = nil, filterText: String = "", stageActionID: DiffOpaqueActionID? = nil) throws -> DiffDocument {
    let file = DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: "swift", isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: unloaded ? nil : [DiffHunk(hunkID: "hunk", header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "new value")])],
      fallback: nil, lane: .unstaged, loadState: unloaded ? .unloaded : nil)
    let summary = DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0)
    let rail = try DiffFileRailSnapshot(rows: [DiffFileRailRow(rowID: "row", path: RepositoryRelativePath(rawValue: "file.swift")!,
      status: .modified, stagedState: .unstaged, additions: 1, deletions: 0, isConflicted: false,
      isPending: false, contentState: .current, stageActionID: stageActionID, unstageActionID: nil)], filterText: filterText, selectedPath: selectedPath.flatMap(RepositoryRelativePath.init(rawValue:)))
    let projection = DiffPaneProjection(protocolVersion: .current, paneContentID: "pane", repositoryID: "repo",
      repositoryDisplayLabel: "Repository", revision: 1, requestID: "request-\(generation)", documentID: "document", generation: generation,
      capturedSource: .uncommitted, selectedRelativeFile: "file.swift", phase: phase, contentState: .current,
      summary: summary, fileRail: rail, capabilities: DiffPaneProjectionCapabilities(
        canRefresh: true, canRetry: false, canToggleFileRail: true),
      pendingOperation: nil, failure: nil, restoreValues: [:], comments: [], commentMutationResult: result)
    return DiffDocument(documentID: "document", sourceKey: CapturedDiffSource.uncommittedDocumentSourceKey, generation: generation, files: [file], summary: summary,
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 4096), capabilities: DiffRendererCapabilities(
        navigation: true, copy: true, fileAction: true, discardHunk: true, commentChip: true), fileRail: rail, diffPane: projection)
  }
}

private actor NativeDiffIntentRecorder: DiffRendererIntentConsuming {
  struct Event: Sendable {
    let intent: DiffRendererIntent
    let identity: DiffRendererIdentity
  }
  private(set) var events: [Event] = []
  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
    events.append(Event(intent: intent, identity: identity))
  }
}

@MainActor
private final class CapturingNativeSessionFactory: DiffRendererRuntimeSessionCreating {
  var session: NativeDiffPaneSession?
  func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    let session = NativeDiffPaneSession(paneID: paneID, intentConsumer: NativeDiffIntentRecorder(), dispatch: unavailableDiffDispatch)
    self.session = session
    return session
  }
}
