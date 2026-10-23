import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapChangesPaneTests: XCTestCase {
  func testRefreshFailurePreservesLastSafeDocumentAndRetryUsesSamePane() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    model.refresh()
    await harness.waitForAcquisitionCount(2)
    harness.failNext()
    await harness.waitUntil { model.inlineFailure != nil }

    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue), ["One.swift"])
    XCTAssertNotNil(model.inlineFailure)
    model.retry()
    await harness.waitForAcquisitionCount(3)
    XCTAssertEqual(model.paneContentID, "changes-pane")
  }

  func testRefreshFailureRetainsRowsAndCallableActions() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)

    model.refresh()
    await harness.waitForAcquisitionCount(2)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.contentState, .current)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID, actionID)
    XCTAssertEqual(model.fileAction(actionID)?.isEligible, true)

    harness.failNext()
    await harness.waitUntil { model.inlineFailure != nil }
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.contentState, .current)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID, actionID)
    XCTAssertNotNil(model.nativeSupport(identity: harness.identity(generation: 1)) { _, _, _ in nil })
    XCTAssertTrue(model.invokeFileAction(actionID))
    await harness.waitUntil { harness.mutatedRepoRoots == ["/captured/repo"] }
  }

  func testRetainedRefreshAndFailureKeepReadAndMutationAuthority() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1, paths: ["One.swift", "Two.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    let line = try XCTUnwrap(snapshot.document.files.first?.hunks?.first?.lines.first)
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let retainedIdentity = try XCTUnwrap(session.renderedIdentities.last)
    let renderCount = session.renderedDocuments.count

    model.refresh()
    await harness.waitForAcquisitionCount(2)
    await harness.waitUntil {
      session.changesPaneUpdates.last?.changesPane?.phase == .ready
    }
    XCTAssertEqual(session.renderedDocuments.count, renderCount)
    XCTAssertEqual(session.renderedIdentities.last, retainedIdentity)
    XCTAssertEqual(retainedIdentity.generation, snapshot.document.generation)
    let copy = DiffRendererIntent.copy(
      DiffCopyIntent(
        range: DiffSelectionAnchor(
          start: DiffLineAnchor(
            fileID: snapshot.document.files[0].fileID, lineID: line.lineID, side: .new, offset: 0),
          end: DiffLineAnchor(
            fileID: snapshot.document.files[0].fileID, lineID: line.lineID, side: .new,
            offset: line.content.utf16.count))))

    XCTAssertTrue(
      model.consumeRendererIntent(
        .navigate(DiffNavigationIntent(target: .nextFile)),
        identity: retainedIdentity))
    XCTAssertTrue(model.consumeRendererIntent(copy, identity: retainedIdentity))
    let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)
    XCTAssertEqual(model.fileAction(actionID)?.isEligible, true)

    harness.failNext()
    await harness.waitUntil { model.inlineFailure != nil }
    XCTAssertTrue(
      model.consumeRendererIntent(
        .navigate(DiffNavigationIntent(target: .previousHunk)), identity: retainedIdentity))
    XCTAssertTrue(model.consumeRendererIntent(copy, identity: retainedIdentity))
    await harness.waitUntil { harness.copiedText.count == 2 }
  }

  func testRefreshWithUnavailableExecutionRevokesRetainedMutationAuthority() async throws {
    for error in [GitRemoteTransportError.unavailable, .staleContext, .invalidRepository] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/captured/repo")
      defer { model.cancel(); harness.cancelAll() }
      model.load()
      await harness.waitForAcquisitionCount(1)
      let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
      harness.completeNext(with: snapshot)
      await harness.waitUntil { model.presentationState == .ready }
      let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)
      model.refresh()
      await harness.waitForAcquisitionCount(2)
      harness.failNext(with: error)
      await harness.waitUntil { model.inlineFailure != nil }
      XCTAssertEqual(model.presentationState, .failure)
      XCTAssertEqual(model.lastSafeDocument?.files, snapshot.document.files)
      XCTAssertNil(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
      XCTAssertNil(model.nativeSupport(identity: harness.identity(generation: 1)) { _, _, _ in nil })
      XCTAssertFalse(model.invokeFileAction(actionID))
    }
  }

  func testRailToggleUpdatesRendererDocumentWithoutRecreatingSession() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    model.toggleFileRail()
    await harness.waitUntil {
      harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.fileRail?.isVisible == true
    }

    XCTAssertEqual(harness.sessionFactory.sessions.count, 1)
    XCTAssertEqual(model.context.fileRailState.isVisible, true)
  }

  func testPersistedFileTargetUpdatesNativeStateWithoutRendererRedelivery() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertTrue(model.selectFile(try RepositoryRelativePath("One.swift"), origin: .native))
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let restoreCount = session.restoredHints.count
    let paneUpdateCount = session.changesPaneUpdates.count

    model.applyPersistedIntent(model.context.replacingSelectedFile("Two.swift"))

    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(model.context.rendererRestoreState.values["focused_file"], "file-1-1")
    XCTAssertEqual(session.restoredHints.count, restoreCount)
    XCTAssertEqual(session.changesPaneUpdates.count, paneUpdateCount)
  }

  func testSelectionReconcilesToNextThenPreviousRow() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "Two.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift", "Three.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    model.refresh()
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Three.swift"]))
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.context.selectedFile, "Three.swift")
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.last?.fileRail?.selectedPath?
        .rawValue,
      "Three.swift")

    model.refresh()
    await harness.waitForAcquisitionCount(3)
    let latest = try XCTUnwrap(harness.acquisitionRequests.last)
    let template = harness.snapshot(generation: 1, paths: ["One.swift"])
    harness.completeNext(with: GitChangesDiffSnapshot(
      repoRoot: template.repoRoot, sourceMode: template.sourceMode, requestID: latest.requestID,
      statusIdentity: latest.statusIdentity, classification: template.classification,
      document: template.document, fileActionsByID: template.fileActionsByID))
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.context.selectedFile, "One.swift")
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.last?.fileRail?.selectedPath?
        .rawValue,
      "One.swift")
  }

  func testSelectionClearsWhenMissingPathHadNoPreviousRailIndex() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "Missing.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertNil(model.context.selectedFile)
  }

  func testUnstageFileRefreshesCurrentStatusRailAndUnstagedLane() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: "/captured/repo", selectedFile: "One.swift", stagedPaths: ["One.swift"])
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1, paths: ["One.swift"], includeUnstageAction: true,
      stagedState: .staged, lane: .staged)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertTrue(model.invokeSelectedFileAction(.unstage))
    await harness.waitForMutation()
    harness.completeMutation()
    await harness.waitForAcquisitionCount(2)
    let refreshed = harness.snapshot(
      generation: try XCTUnwrap(harness.acquisitionRequests.last).generation, paths: ["One.swift"], includeStageAction: true,
      stagedState: .unstaged, lane: .unstaged)
    harness.completeNext(with: refreshed)
    await model.nativeActionTail?.value
    XCTAssertEqual(model.presentationState, .ready)

    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.status, .modified)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.stagedState, .unstaged)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows.first?.unstageActionID)
    let stageActionID = try XCTUnwrap(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
    XCTAssertEqual(model.fileAction(stageActionID)?.operation, .stage)
    XCTAssertEqual(model.fileAction(stageActionID)?.isEligible, true)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.lane, .unstaged)
  }

  func testPendingFileActionsArePathScopedAndOlderCompletionKeepsNewerPending() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1, paths: ["One.swift", "Two.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    let rows = try XCTUnwrap(snapshot.document.fileRail?.rows)
    let firstActionID = try XCTUnwrap(rows[0].stageActionID)
    let secondActionID = try XCTUnwrap(rows[1].stageActionID)

    model.invokeFileAction(firstActionID)
    await harness.waitForMutationCount(1)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [true, false])
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[0].stageActionID)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows[1].stageActionID, secondActionID)
    XCTAssertEqual(model.fileAction(firstActionID)?.isEligible, false)
    XCTAssertEqual(model.fileAction(secondActionID)?.isEligible, true)

    model.invokeFileAction(secondActionID)
    XCTAssertEqual(harness.mutationOperationIDs.count, 1, "The second write must wait for the first refresh")
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [true, true])

    harness.completeMutation(at: 0)
    await harness.waitForAcquisitionCount(2)
    XCTAssertEqual(Set(harness.acquisitionRequests[1].pendingOperations.flatMap(\.paths)), Set(rows.map(\.path)))
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [true, true])
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[0].stageActionID)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[1].stageActionID)

    harness.completeNext(
      with: harness.snapshot(
        generation: try XCTUnwrap(harness.acquisitionRequests.last).generation,
        paths: ["One.swift", "Two.swift"], includeStageAction: true))
    await harness.waitForMutationCount(2)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [false, true])
    XCTAssertNotNil(model.lastSafeDocument?.fileRail?.rows[0].stageActionID)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[1].stageActionID)
  }

  func testFallbackSelectionAndFileNavigationUpdateDurableRailPath() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.fallbackSnapshot(
        generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertTrue(model.selectFile(try RepositoryRelativePath("Two.swift"), origin: .tree))
    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertTrue(model.navigate(.previousFile))
    XCTAssertEqual(model.context.selectedFile, "One.swift")
    XCTAssertTrue(model.navigate(.nextFile))
    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(model.context.rendererRestoreState.values["focused_file"], "fallback-1")
    await harness.waitUntil {
      harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.fileRail?.selectedPath?
        .rawValue
        == "Two.swift"
    }
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.selectedPath?.rawValue, "Two.swift")
  }

  func testRendererSelectionAndFilterRequireCurrentIdentityAndCurrentRailPath() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let identity = harness.identity(generation: 1)
    let stale = DiffRendererIdentity(
      requestID: identity.requestID, paneID: identity.paneID,
      documentID: identity.documentID, generation: 0)

    XCTAssertFalse(
      model.consumeRendererIntent(
        .selectFile(
          DiffFileSelectionIntent(
            path: try RepositoryRelativePath("Two.swift"), origin: .tree)), identity: stale))
    XCTAssertFalse(
      model.consumeRendererIntent(
        .selectFile(
          DiffFileSelectionIntent(
            path: try RepositoryRelativePath("Missing.swift"), origin: .tree)), identity: identity))
    XCTAssertTrue(
      model.consumeRendererIntent(
        .selectFile(
          DiffFileSelectionIntent(
            path: try RepositoryRelativePath("Two.swift"), origin: .tree)), identity: identity))
    XCTAssertTrue(
      model.consumeRendererIntent(
        .changeFileRailFilter(try DiffFileRailFilterState(filterText: "  Two  ", origin: .tree)),
        identity: identity))

    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(model.context.fileRailState.filterText, "Two")
  }

  func testSelectedFileActionAndRendererOpaqueActionUseCurrentNativeLookup() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)

    XCTAssertFalse(
      model.consumeRendererIntent(
        .invokeFileAction(DiffFileActionIntent(actionID: try DiffOpaqueActionID("forged"))),
        identity: harness.identity(generation: 1)))
    XCTAssertTrue(model.invokeSelectedFileAction(.stage))
    await harness.waitForMutationCount(1)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.isPending, true)

    XCTAssertFalse(
      model.consumeRendererIntent(
        .invokeFileAction(DiffFileActionIntent(actionID: actionID)),
        identity: harness.identity(generation: 1)))
  }

  func testFileActionFailureKeepsSafeContentAndRecordsBoundedFailure() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertTrue(model.invokeSelectedFileAction(.stage))
    await harness.waitForMutationCount(1)
    harness.failMutation()
    await harness.waitUntil {
      model.inlineFailure?.diagnosticCode == "git_changes_file_action_failed"
        && harness.fileActionFailureCount == 1
    }

    XCTAssertEqual(model.lastSafeDocument?.documentID, snapshot.document.documentID)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.isPending, false)
    XCTAssertEqual(harness.fileActionFailureCount, 1)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(harness.acquisitionFailureCount, 0)
  }

  func testReadOnlyNavigationAndCopyUseCurrentNativeDocument() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let identity = harness.identity(generation: 1)
    let document = try XCTUnwrap(model.lastSafeDocument)
    let firstLine = try XCTUnwrap(document.files.first?.hunks?.first?.lines.first)

    XCTAssertTrue(model.navigate(.nextFile))
    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertTrue(model.navigate(.previousHunk))
    XCTAssertEqual(model.context.selectedFile, "One.swift")
    XCTAssertTrue(
      model.consumeRendererIntent(
        .copy(
          DiffCopyIntent(
            range: DiffSelectionAnchor(
              start: DiffLineAnchor(
                fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 0),
              end: DiffLineAnchor(
                fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new,
                offset: firstLine.content.count)))),
        identity: identity))
    await harness.waitUntil { harness.copiedText.count == 1 }
    XCTAssertEqual(harness.copiedText, [firstLine.content])
    XCTAssertFalse(
      model.consumeRendererIntent(
        .discardHunk(DiffHunkIntent(fileID: document.files[0].fileID, hunkID: "hunk-0")),
        identity: identity))
    let invalidSelections = [
      DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 4),
        end: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 1)),
      DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: "missing", lineID: firstLine.lineID, side: .new, offset: 0),
        end: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 1)),
      DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .old, offset: 0),
        end: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 1)),
      DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new, offset: 0),
        end: DiffLineAnchor(
          fileID: document.files[0].fileID, lineID: firstLine.lineID, side: .new,
          offset: firstLine.content.utf16.count + 1)),
    ]
    for selection in invalidSelections {
      XCTAssertFalse(
        model.consumeRendererIntent(
          .copy(DiffCopyIntent(range: selection)), identity: identity))
    }
    XCTAssertEqual(harness.copiedText.count, 1)
  }

  func testCancelRejectsLateAcquisitionAndClearsRendererAuthority() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { harness.cancelAll() }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let late = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    model.cancel()
    harness.completeNext(with: late)
    for _ in 0..<20 { await Task.yield() }

    XCTAssertNil(model.lastSafeDocument)
    XCTAssertNil(model.fileAction(try XCTUnwrap(late.document.fileRail?.rows.first?.stageActionID)))
    XCTAssertTrue(
      harness.diagnostics.contains {
        $0.phase == .cleanup && $0.result == .cancelled
      })
  }

  func testCancelDuringPendingMutationClearsAuthorityAndRejectsLateCompletion() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer { harness.cancelAll() }

    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertTrue(model.invokeSelectedFileAction(.stage))
    await harness.waitForMutationCount(1)

    model.cancel()
    harness.completeMutation()
    for _ in 0..<20 { await Task.yield() }

    XCTAssertNil(model.fileAction(try XCTUnwrap(snapshot.document.fileRail?.rows[0].stageActionID)))
    XCTAssertFalse(model.invokeSelectedFileAction(.stage))
    XCTAssertEqual(harness.acquisitionRequests.count, 1)
    XCTAssertTrue(
      harness.diagnostics.contains {
        $0.phase == .cleanup && $0.result == .cancelled
      })
  }

  func testAcquisitionFailureEmitsAllowlistedDiagnosticAndActivitySignal() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/private/secret/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    model.refresh()
    await harness.waitForAcquisitionCount(2)
    harness.failNext()
    await harness.waitUntil {
      model.presentationState == .ready
        && harness.diagnostics.contains(where: { $0.result == .failed })
        && harness.acquisitionFailureCount == 1
    }

    let failure = try XCTUnwrap(harness.diagnostics.last { $0.result == .failed })
    XCTAssertEqual(failure.phase, .acquisition)
    XCTAssertEqual(
      failure.repositoryIdentity,
      ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: "/private/secret/repo"))
    XCTAssertEqual(failure.diagnosticCode, "git_changes_diff_command_failed")
    XCTAssertEqual(harness.acquisitionFailureCount, 1)
    XCTAssertFalse(String(describing: failure).contains("/private/secret/repo"))
  }

  func testInitialRestoreAcquisitionFailureDoesNotAppendUserActivity() async {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.failNext()
    await harness.waitUntil { model.presentationState == .failure }
    for _ in 0..<20 { await Task.yield() }

    XCTAssertEqual(harness.acquisitionFailureCount, 0)
  }

  func testProductionMissingAndNonRepositoryErrorsKeepCapturedPaneUnavailableForRetry() async {
    for error in [
      GitErrorClassifier.pathMissing(originalPath: "/captured/repo"),
      GitContractError(
        code: .notARepository,
        repoRoot: "/captured/repo",
        operationFamily: .refresh,
        diagnosticCode: "git_not_a_repository",
        retrySuitability: .notRetryable,
        message: "The local path is not inside a Git repository."),
    ] {
      let harness = ChangesPaneRuntimeHarness()
      harness.failNextRefresh(with: error)
      let model = harness.makeModel(repoRoot: "/captured/repo")

      model.load()
      await harness.waitUntil { model.presentationState != .loading }

      XCTAssertEqual(model.context.repoRoot, "/captured/repo")
      XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_changes_repository_unavailable")
      XCTAssertEqual(harness.refreshedRepoRoots, ["/captured/repo"])
      model.retry()
      await harness.waitForAcquisitionCount(1)
      XCTAssertEqual(harness.refreshedRepoRoots, ["/captured/repo", "/captured/repo"])
      model.cancel()
      harness.cancelAll()
    }
  }
}
