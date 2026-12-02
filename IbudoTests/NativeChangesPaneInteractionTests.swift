import AppKit
import IbudoCore
import IbudoDiffRuntime
import XCTest
import SwiftUI
@testable import IbudoAppShell

@MainActor
final class NativeChangesPaneInteractionTests: XCTestCase {
  func testUnchangedAcquisitionKeepsCommentEditorOwnershipUntilSourceChanges() throws {
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer())
    defer { state.release() }
    let editor = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    try state.install(document(generation: 1), identity: identity(1))
    state.commentEditorWindow = editor
    try state.install(document(generation: 2), identity: identity(2))
    XCTAssertTrue(state.commentEditorWindow === editor)
    try state.install(document(generation: 3, source: "other"), identity: identity(3))
    XCTAssertNil(state.commentEditorWindow)
  }

  func testUnchangedNativeGenerationRetainsLoadedCommentContext() async throws {
    let file = DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "hunk", header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "line", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: "value")])], fallback: nil)
    func context(_ generation: Int) -> GitFocusedRepoContext {
      GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
        sourcePaneTitle: "Changes", sourcePaneIndex: 0, localCWD: "/test", cwdSource: .requested,
        repositoryID: GitRepositoryID(root: "/test"), repoRoot: "/test", pathKind: .directory,
        resolvedAt: .distantPast, requestID: GitRequestID("request-\(generation)"), contextGeneration: generation)
    }
    let source = GitSidebarCommentSource(context: context(1), file: file, remoteTarget: nil, contextLines: 23)
    let anchor = DiffSelectionAnchor(start: DiffLineAnchor(fileID: "file", lineID: "line", side: .new, offset: 0),
      end: DiffLineAnchor(fileID: "file", lineID: "line", side: .new, offset: 5))
    let comment = try XCTUnwrap(source.comment(anchor: anchor, text: "Keep context"))
    var reads = 0
    var provider = GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in file })
    provider.contextFile = { _, _, _, _ in reads += 1; return file }
    provider.commentSession = { context, file, count in
      GitSidebarCommentSession(source: GitSidebarCommentSource(context: context, file: file,
        remoteTarget: nil, contextLines: count)) { _ in .updated }
    }
    let syntax = GitSidebarSyntaxState()
    func view(_ generation: Int) -> GitSidebarExpandableDiff {
      GitSidebarExpandableDiff(file: file, width: 600, comments: [comment], context: context(generation),
        provider: provider, syntax: syntax, nativeInteraction: GitDiffNativeInteraction(
          hints: DiffRestoreHints(focusedTarget: nil, selection: nil), revision: 0,
          selectionChanged: { _, _ in }, editorWindowChanged: { _ in }))
    }
    let host = NSHostingView(rootView: view(1))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    for _ in 0..<20 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(reads, 1)
    host.rootView = view(2)
    for _ in 0..<20 {
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(reads, 1, "A native acquisition generation must not discard unchanged loaded context")
  }

  func testPendingEligibilityMatchesSidebarAndExpandAllRevealsFirstFile() throws {
    let file = reviewFile("displayed")
    let snapshot = GitRepositorySnapshot(repositoryID: GitRepositoryID(root: "/test"), displayName: "test",
      workingTree: GitWorkingTreeSnapshot(changedFiles: [GitChangedFile(path: file.displayPath)]))
    let context = GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Changes", sourcePaneIndex: 0, localCWD: "/test", cwdSource: .requested,
      repositoryID: snapshot.repositoryID, repoRoot: "/test", snapshot: snapshot, resolvedAt: .distantPast,
      requestID: GitRequestID("request-1"), contextGeneration: 1)
    var provider = GitSidebarDiffProvider.unavailable
    provider.revert = { _, _ in nil }
    var paths: Set<String> = []
    var bulk = false
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer(),
      supportProvider: { _ in NativeChangesPaneSupport(context: context, provider: provider, sourceComments: [],
        canMutate: true, pendingFilePaths: paths, isBulkOperationPending: bulk, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    let document = try reviewDocument(file)
    try state.install(document, identity: identity(1))
    XCTAssertTrue(state.canStageOrUnstageAll)
    XCTAssertTrue(state.canRevertFiles)
    state.toggleAllExpanded()
    XCTAssertEqual(state.pendingScrollTarget, file.displayPath)
    XCTAssertEqual(state.activation, 1)
    for (pending, pendingBulk, checkbox) in [(Set(["other.swift"]), false, true),
      (Set([file.displayPath]), false, false), (Set<String>(), true, false)] {
      paths = pending; bulk = pendingBulk
      try state.update(document)
      XCTAssertFalse(state.canStageOrUnstageAll)
      XCTAssertFalse(state.canRevertFiles)
      XCTAssertEqual(state.checkboxAction(for: try XCTUnwrap(state.rows.first)) != nil, checkbox)
      XCTAssertEqual(state.canStageHunks(in: file), checkbox)
    }
  }

  func testOrdinaryHunksRemainEnabledWithUnrelatedConflict() throws {
    let file = reviewFile("ordinary")
    let snapshot = GitRepositorySnapshot(repositoryID: GitRepositoryID(root: "/test"), displayName: "test",
      workingTree: GitWorkingTreeSnapshot(changedFiles: [GitChangedFile(path: file.displayPath),
        GitChangedFile(path: "conflict.txt", status: .conflicted, unstagedState: .modified)]))
    let context = GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Changes", sourcePaneIndex: 0, localCWD: "/test", cwdSource: .requested,
      repositoryID: snapshot.repositoryID, repoRoot: "/test", snapshot: snapshot, resolvedAt: .distantPast,
      requestID: GitRequestID("request-1"), contextGeneration: 1)
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer(),
      supportProvider: { _ in NativeChangesPaneSupport(context: context, provider: .unavailable, sourceComments: [],
        canMutate: true, stageOrUnstageAll: { nil }) })
    defer { state.release() }
    try state.install(reviewDocument(file), identity: identity(1))
    XCTAssertFalse(state.canStageOrUnstageAll)
    XCTAssertTrue(state.canStageHunks(in: file))
    XCTAssertNotNil(state.checkboxAction(for: try XCTUnwrap(state.rows.first)))
  }

  func testMarkAllViewedPublishesFreshBytesBeforeMarkingLoadedFile() async throws {
    let old = reviewFile("old")
    let fresh = reviewFile("fresh")
    let context = GitFocusedRepoContext(workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Changes", sourcePaneIndex: 0, localCWD: "/test", cwdSource: .requested,
      repositoryID: GitRepositoryID(root: "/test"), repoRoot: "/test", resolvedAt: .distantPast,
      requestID: GitRequestID("request-1"), contextGeneration: 1)
    var publish: ((DiffFile) throws -> Void)?
    let support = NativeChangesPaneSupport(context: context,
      provider: GitSidebarDiffProvider(statistics: { _ in [:] }, file: { _, _, _ in fresh }),
      sourceComments: [], canMutate: true, reviewFile: { _ in try publish?(fresh); return [fresh] }, stageOrUnstageAll: { nil })
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer(), supportProvider: { _ in support })
    defer { state.release() }
    try state.install(reviewDocument(old), identity: identity(1))
    publish = { try state.update(self.reviewDocument($0)) }
    state.toggleAllReviewed()
    await state.reviewTask?.value
    XCTAssertEqual(state.document?.files, [fresh])
    XCTAssertFalse(state.isMarkingAllReviewed)
    XCTAssertEqual(state.reviewedPaths, [fresh.displayPath])
  }

  func testViewedMarksBelongToTheDocumentSource() throws {
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer())
    defer { state.release() }
    let file = reviewFile("same")
    try state.install(reviewDocument(file), identity: identity(1))
    state.toggleReviewed(file.displayPath)
    try state.install(reviewDocument(file, source: "commit"), identity: identity(1))
    XCTAssertTrue(state.reviewedPaths.isEmpty)
    try state.install(reviewDocument(file), identity: identity(1))
    XCTAssertEqual(state.reviewedPaths, [file.displayPath])
  }

  func testLazyRevealKeepsTargetUntilAcceptedFileContentArrives() throws {
    let state = NativeChangesPaneState(paneID: "pane", intentConsumer: DisabledDiffRendererIntentConsumer())
    defer { state.release() }
    let loaded = reviewFile("ready")
    let unloaded = DiffFile(fileID: loaded.fileID, displayPath: loaded.displayPath, oldDisplayPath: nil,
      status: .modified, stats: loaded.stats, language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: nil, fallback: nil, lane: .unstaged, loadState: .unloaded)
    try state.install(reviewDocument(unloaded), identity: identity(1))
    try state.activate(unloaded.fileID)
    XCTAssertNil(state.revealReadyTarget)
    XCTAssertEqual(state.pendingScrollTarget, unloaded.displayPath)
    try state.update(reviewDocument(loaded))
    XCTAssertEqual(state.revealReadyTarget, loaded.displayPath)
  }

  private func reviewFile(_ text: String) -> DiffFile {
    DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 0), language: nil, isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "hunk", header: "@@ -1 +1 @@",
        oldRange: DiffRange(start: 1, count: 0), newRange: DiffRange(start: 1, count: 1),
        lines: [DiffLine(lineID: "line", kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: text)])], fallback: nil)
  }

  private func reviewDocument(_ file: DiffFile, source: String = "source") throws -> DiffDocument {
    let rail = try DiffFileRailSnapshot(rows: [DiffFileRailRow(rowID: "row", path: RepositoryRelativePath(file.displayPath),
      status: .modified, stagedState: .unstaged, additions: 1, deletions: 0, isConflicted: false,
      isPending: false, contentState: .current, stageActionID: DiffOpaqueActionID("stage"), unstageActionID: nil)])
    return DiffDocument(documentID: "document", sourceKey: source, generation: 1, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: DiffRendererCapabilities(fileAction: true), fileRail: rail)
  }

  private func identity(_ generation: Int) -> DiffRendererIdentity {
    DiffRendererIdentity(requestID: "request-\(generation)", paneID: "pane", documentID: "document", generation: generation)
  }

  private func document(generation: Int, source: String = "source") -> DiffDocument {
    DiffDocument(documentID: "document", sourceKey: source, generation: generation, files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0), capabilities: .disabled)
  }
}
