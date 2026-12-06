import Foundation
import IbudoCommands
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import XCTest
@testable import IbudoCore
@testable import IbudoAppShell

@MainActor
final class ComposerRemoteCommentRuntimeTests: XCTestCase {
  func testPreviewMutationsReopenAndGenerationInvalidationKeepCapturedDraft() async throws {
    let fixture = try await FilePreviewCommentRuntimeFixture()
    let runtime = fixture.runtime
    let store = runtime.workspaceTabStore
    let launch = SSHPaneLaunchIdentity.testProfile(address: "remote")
    guard case .created(let sourceID) = store.createSSHTerminalPane(launchIdentity: launch) else {
      return XCTFail("SSH pane creation failed")
    }
    let target = target(pane: sourceID)
    let location = try RemoteFileLocation(sourcePaneContentID: sourceID, launchIdentity: launch,
      rootPath: "/project", path: "/project/file.swift")
    let authority = Authority()
    authority.target = target
    let remote = RemoteFilePreviewRuntime(capture: { _, capturedTarget in
      .init(reader: { _, _ in
        .read(.init(kind: .file, size: 12, offset: 0, text: "first\nsecond", isBinary: false,
          hasMore: false, data: Data("first\nsecond".utf8), revision: String(repeating: "a", count: 64)))
      }, isCurrent: { authority.current && authority.target == capturedTarget })
    }, restoredShellTarget: { _ in authority.target })
    runtime.filePreviewRuntimeStore.remoteRuntime = remote
    try remote.capture(location, target: target)
    guard case .created(let paneID) = store.createOrFocusLocalFilePreviewPane(
      context: FilePreviewPaneContext(location: .remote(location))) else {
      return XCTFail("Preview creation failed")
    }
    await runtime.filePreviewRuntimeStore.reconcile(workspaces: runtime.workspaceStore.workspaces.map {
      .init(workspaceID: $0.id, tabs: $0.tabStore.tabs)
    })
    let previewRequestID = runtime.filePreviewRuntimeStore.model(for: paneID)?.currentRequestID
    let bridge = FilePreviewSourceCommentRuntimeBridge(workspaceStore: runtime.workspaceStore,
      runtimeStore: runtime.filePreviewRuntimeStore, refreshWorkspaceProjection: {})
    let add = FilePreviewSourceCommentAddRequest(workspaceTabID: fixture.tabID,
      paneContentID: paneID, location: .remote(location), remoteTarget: target, previewRequestID: previewRequestID,
      lineRange: try .init(startLine: 1, endLine: 2), selectedText: "first\nsecond", commentText: "Note")
    let addition = await bridge.addSourceComment(add)
    XCTAssertEqual(addition, .updated)
    let comment = try XCTUnwrap(store.selectedTabComposerState?.composerDraft.sourceComments.first)
    let edit = FilePreviewSourceCommentEditRequest(workspaceTabID: fixture.tabID,
      paneContentID: paneID, location: .remote(location), remoteTarget: target, previewRequestID: previewRequestID,
      commentID: comment.id, commentText: "Edited")
    let editResult1 = await bridge.updateSourceComment(edit)
    XCTAssertEqual(editResult1, .updated)
    let changedTextAddition = await bridge.addSourceComment(.init(workspaceTabID: fixture.tabID,
      paneContentID: paneID, location: .remote(location), remoteTarget: target, previewRequestID: previewRequestID,
      lineRange: add.lineRange, selectedText: "changed", commentText: "Stale"))
    XCTAssertEqual(changedTextAddition, .stalePreview)
    _ = store.closePaneContent(paneID, in: fixture.tabID)
    await runtime.filePreviewRuntimeStore.reconcile(workspaces: runtime.workspaceStore.workspaces.map {
      .init(workspaceID: $0.id, tabs: $0.tabStore.tabs)
    })
    XCTAssertTrue(runtime.composerCommentSourceIsAvailable(comment, tabID: fixture.tabID))
    _ = runtime.paneCreateServer
    openWorkspaceTabComposerSourceComment(tabID: fixture.tabID, commentID: comment.id,
      runtime: runtime, projection: fixture.projection)
    try await waitForPaneArrival {
      store.selectedTab?.paneContents.contains { $0.filePreviewContext?.location == .remote(location) }
        == true
    }
    let reopened = try XCTUnwrap(store.selectedTab?.paneContents.first {
      $0.filePreviewContext?.location == .remote(location)
    })
    XCTAssertNotEqual(reopened.id, paneID)
    let editResult2 = await bridge.updateSourceComment(edit)
    XCTAssertEqual(editResult2, .stalePreview)
    authority.current = false
    XCTAssertFalse(runtime.composerCommentSourceIsAvailable(comment, tabID: fixture.tabID))
    let snapshot = try XCTUnwrap(store.selectedTabComposerState?.composerDraft)
    XCTAssertEqual(snapshot.renderableText, "Comments:\n- /project/file.swift:L1-L2\n  Edited")
    let staleAddition = await bridge.addSourceComment(add)
    XCTAssertEqual(staleAddition, .stalePreview)
    authority.target = self.target(pane: sourceID, sessionID: "reconnected")
    authority.current = true
    _ = remote.prepareRecovery(location)
    XCTAssertNotEqual(remote.commentTarget(for: location), target)
    XCTAssertFalse(runtime.composerCommentSourceIsAvailable(comment, tabID: fixture.tabID))
    let editResult3 = await bridge.updateSourceComment(edit)
    XCTAssertEqual(editResult3, .stalePreview)
    XCTAssertEqual(store.removeComposerSourceComment(comment.id, for: fixture.tabID), .updated(fixture.tabID))
    XCTAssertTrue(store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)
  }

  func testRemoteChangesRejectsStaleAuthorityAndKeepsOrdinaryRefreshProjection() throws {
    let authority = Authority()
    let target = target(pane: "ssh")
    authority.target = target
    let repository = GitRepositoryID(root: "/project", endpoint: .ssh(.testProfile(address: "remote")))
    let store = WorkspaceTabStore()
    let factory = DiffPaneRuntimeSessionFactory()
    let handle = DiffRendererRuntimeHandle(paneID: "changes", sessionFactory: factory)
    let context = DiffPaneContext(repoRoot: "/project", repositoryID: repository,
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: store.selectedTabID,
      sourcePaneContentID: "ssh", selectedFile: "file.swift")
    let model = DiffPaneRuntimeModel(paneContentID: "changes", capturedContext: context, handle: handle,
      dependencies: DiffPaneRuntimeDependencies(commentTarget: { authority.target },
        commentSourceIsCurrent: { authority.current }, refreshStatus: { _, _ in throw TestError.unused },
        acquireDiff: { _ in throw TestError.unused }, mutateFile: { _, _, _ in throw TestError.unused }))
    model.commentOwner = { DiffPaneCommentOwner(store: store, tabID: store.selectedTabID) }
    model.presentationState = .ready
    model.presentedRequestID = .init("request")
    model.lastSafeDocument = document()
    let identity = DiffRendererIdentity(requestID: "request", paneID: "changes", documentID: "doc", generation: 1)
    let range = DiffSelectionAnchor(start: .init(fileID: "file", lineID: "line", side: .new, offset: 0),
      end: .init(fileID: "file", lineID: "line", side: .new, offset: 4))
    XCTAssertTrue(model.createComment(.init(mutationID: "create", commentID: "comment", range: range,
      commentText: "Note"), identity: identity))
    XCTAssertEqual(model.commentMutationResult, .init(mutationID: "create", succeeded: true))
    let saved = try XCTUnwrap(store.selectedTabComposerState?.composerDraft.sourceComments.first)
    XCTAssertEqual(saved.remoteTarget, target)
    XCTAssertEqual(saved.location.remote?.sourcePaneContentID, "ssh")
    XCTAssertTrue(model.updateComment(.init(mutationID: "edit", commentID: "comment", commentText: "Edited"), identity: identity))
    XCTAssertEqual(model.projectedComments(in: document(lineID: "refreshed")).count, 1)
    XCTAssertTrue(model.projectedComments(in: document(content: "changed")).isEmpty)
    authority.current = false
    XCTAssertTrue(model.projectedComments(in: document()).isEmpty)
    XCTAssertFalse(model.removeComment(.init(mutationID: "delete", commentID: "comment"), identity: identity))
    XCTAssertEqual(model.commentMutationResult, .init(mutationID: "delete", succeeded: false))
    XCTAssertEqual(store.selectedTabComposerState?.composerDraft.sourceComments.count, 1)
    authority.current = true
    authority.target = self.target(pane: "ssh", sessionID: "reconnected")
    XCTAssertTrue(model.projectedComments(in: document()).isEmpty)
    XCTAssertFalse(model.updateComment(.init(mutationID: "reconnected", commentID: "comment", commentText: "Wrong source"), identity: identity))
    model.cancel()
  }

  func testCapturedChangesPublishesInvalidationWithoutRefetchOrDraftMutation() async throws {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    for source in [CapturedDiffSource.commit(objectID: objectID), .stash(ref: "stash@{0}", objectID: objectID)] {
      let authority = Authority()
      let target = target(pane: "ssh")
      let launch = SSHPaneLaunchIdentity.testProfile(address: "remote")
      let repository = GitRepositoryID(root: "/project", endpoint: .ssh(launch))
      let workspace = WorkspaceStore()
      let store = workspace.selectedTabStore
      let factory = DiffPaneRuntimeSessionFactory()
      let context = DiffPaneContext(repoRoot: "/project", repositoryID: repository,
        sourceWorkspaceID: workspace.selectedWorkspaceID, sourceWorkspaceTabID: store.selectedTabID,
        sourcePaneContentID: "ssh", selectedFile: "file.swift", capturedSource: source)
      guard case .created(let paneID) = store.createOrFocusDiffPane(context: context) else {
        return XCTFail("Changes creation failed")
      }
      let template = document()
      let dependencies = DiffPaneRuntimeDependencies(commentTarget: { target },
        commentSourceIsCurrent: { authority.current }, refreshStatus: { _, _ in throw TestError.unused },
        acquireDiff: { _ in throw TestError.unused }, acquireCapturedDiff: { request in
          await MainActor.run { authority.acquisitions += 1 }
          let document = DiffDocument(documentID: request.documentID, sourceKey: template.sourceKey,
            generation: request.generation, files: template.files, summary: template.summary,
            renderPolicy: template.renderPolicy, capabilities: template.capabilities,
            fileRail: try DiffFileRailSnapshot(rows: [DiffFileRailRow(rowID: "file",
              path: RepositoryRelativePath(rawValue: "file.swift")!, status: .modified,
              stagedState: .unstaged, additions: 1, deletions: 0, isConflicted: false, isPending: false,
              contentState: .current, stageActionID: nil, unstageActionID: nil)]))
          return GitCapturedDiffSnapshot(repoRoot: request.repoRoot, repositoryID: request.repositoryID,
            requestID: request.requestID, source: request.source, classification: .complete, document: document)
        }, resolveCurrentStashEntry: { _, objectID, _ in
          GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "Captured")
        }, mutateFile: { _, _, _ in throw TestError.unused })
      let coordinator = DiffRuntimeCoordinator(workspaceStore: workspace,
        runtimeStore: DiffRendererRuntimeStore { id in
          DiffRendererRuntimeHandle(paneID: id, sessionFactory: factory)
        }, documentProviderFactory: nil, diffPaneRuntimeDependencies: dependencies)
      let range = DiffSelectionAnchor(start: .init(fileID: "file", lineID: "line", side: .new, offset: 0),
        end: .init(fileID: "file", lineID: "line", side: .new, offset: 4))
      let selection = try XCTUnwrap(ComposerDiffSelection.resolve(range, in: template,
        repoRoot: "/project", repositoryID: repository, remoteTarget: target))
      let comment = try ComposerSourceComment(id: .init("saved"), location: selection.location,
        lineRange: selection.lineRange, selectedText: selection.selectedText, commentText: "Saved",
        diffSide: .new, diffProvenance: .init(sourceKey: template.sourceKey, anchor: range,
          selectedTextDigest: selection.selectedTextDigest, diffContext: context), remoteTarget: target)
      _ = store.addComposerSourceComment(comment, for: store.selectedTabID)
      let pane = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.id == paneID })
      _ = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })(.init(
        workspaceTabID: store.selectedTabID, paneContentID: paneID, displayIndex: 1,
        title: "Changes", kind: .diff, paneContent: pane, isKeyboardFocused: true))
      try await waitUntil {
        coordinator.diffPanePresentationState(for: paneID) == .ready
          && factory.sessions.first?.diffPaneUpdates.last?.capabilities.commentChip == true
      }
      let session = try XCTUnwrap(factory.sessions.first)
      XCTAssertEqual(session.renderedDocuments.last?.diffPane?.comments.count, 1)
      let updateCount = session.diffPaneUpdates.count
      coordinator.reconcileCommentSources()
      for _ in 0..<10 { await Task.yield() }
      XCTAssertEqual(session.diffPaneUpdates.count, updateCount)
      authority.current = false
      coordinator.scheduleReconcile()
      try await waitUntil { session.diffPaneUpdates.count > updateCount }
      let published = try XCTUnwrap(session.diffPaneUpdates.last)
      XCTAssertFalse(published.capabilities.commentChip)
      XCTAssertTrue(published.diffPane?.comments.isEmpty == true)
      XCTAssertEqual(store.selectedTabComposerState?.composerDraft.sourceComments, [comment])
      XCTAssertEqual(authority.acquisitions, 1)
      let count = session.diffPaneUpdates.count
      coordinator.reconcileCommentSources()
      for _ in 0..<10 { await Task.yield() }
      XCTAssertEqual(session.diffPaneUpdates.count, count)
      await coordinator.releaseAll()
    }
  }

  func testNativePreviewUsesRecoveredRemoteSourceWithoutChangingCapturedRepository() throws {
    let authority = Authority()
    authority.target = target(pane: "replacement-ssh")
    let repository = GitRepositoryID(root: "/project", endpoint: .ssh(.testProfile(address: "remote")))
    let context = DiffPaneContext(repoRoot: repository.root, repositoryID: repository,
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "original-ssh", selectedFile: "file.swift")
    let model = DiffPaneRuntimeModel(paneContentID: "changes", capturedContext: context,
      handle: DiffRendererRuntimeHandle(paneID: "changes", sessionFactory: DiffPaneRuntimeSessionFactory()),
      dependencies: DiffPaneRuntimeDependencies(commentTarget: { authority.target },
        commentSourceIsCurrent: { authority.current }, refreshStatus: { _, _ in throw TestError.unused },
        acquireDiff: { _ in throw TestError.unused }, mutateFile: { _, _, _ in throw TestError.unused }))
    defer { model.cancel() }
    model.presentationState = .ready
    model.generation = 1
    model.requestID = .init("request")
    model.presentedRequestID = .init("request")
    model.lastSafeDocument = document()
    model.baseSnapshot = GitWorkingTreeDiffSnapshot(repoRoot: repository.root, repositoryID: repository,
      requestID: .init("request"), statusIdentity: .init("request"),
      classification: .complete, document: document(), fileActionsByID: [:])
    let identity = DiffRendererIdentity(requestID: "request", paneID: "changes", documentID: "doc", generation: 1)
    var previews: [(DiffPaneContext, PaneContentID, String)] = []
    let support = try XCTUnwrap(model.nativeSupport(identity: identity) { captured, source, path in
      previews.append((captured, source, path))
      return nil
    })
    XCTAssertNil(support.provider.performFileAction(support.context, "file.swift", .openPreview))
    XCTAssertEqual(previews.count, 1)
    XCTAssertEqual(previews.first?.0, context)
    XCTAssertEqual(previews.first?.1, "replacement-ssh")
    XCTAssertEqual(previews.first?.2, "/project/file.swift")
    XCTAssertEqual(model.context.sourcePaneContentID, "original-ssh")
    authority.current = false
    XCTAssertNotNil(support.provider.performFileAction(support.context, "file.swift", .openPreview))
    authority.current = true
    authority.target = nil
    XCTAssertNotNil(support.provider.performFileAction(support.context, "file.swift", .openPreview))
    XCTAssertEqual(previews.count, 1)
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Expected runtime transition")
  }

  private func target(pane: PaneContentID, sessionID: String = "session") -> TerminalContextTarget {
    TerminalContextTarget(locality: .remote, paneContentID: pane, cwdSource: .sshRemote,
      path: "/project", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: sessionID,
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
  }

  private func document(lineID: String = "line", content: String = "text") -> DiffDocument {
    DiffDocument(documentID: "doc", sourceKey: "source", generation: 1,
      files: [DiffFile(fileID: "file", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
        stats: .init(additions: 1, deletions: 0), language: "swift", isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "hunk", header: "",
          oldRange: .init(start: 1, count: 1), newRange: .init(start: 1, count: 1),
          lines: [DiffLine(lineID: lineID, kind: .addition, oldLineNumber: nil, newLineNumber: 1, content: content)])], fallback: nil)],
      summary: .init(filesChanged: 1, additions: 1, deletions: 0),
      renderPolicy: .init(boundedFallbackBytes: 1024), capabilities: .init(commentChip: true))
  }

  @MainActor
  private final class Authority {
    var current = true
    var acquisitions = 0
    var target: TerminalContextTarget?
  }
  private enum TestError: Error { case unused }
}
