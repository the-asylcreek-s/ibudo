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
    await harness.waitUntil { model.presentationState == .failure }

    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue), ["One.swift"])
    XCTAssertNotNil(model.inlineFailure)
    model.retry()
    await harness.waitForAcquisitionCount(3)
    XCTAssertEqual(model.paneContentID, "changes-pane")
  }

  func testRefreshImmediatelyStalesRetainedRowsAndActionsThroughFailure() async throws {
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
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.contentState, .stale)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
    XCTAssertEqual(model.fileAction(actionID)?.isEligible, false)

    harness.failNext()
    await harness.waitUntil { model.presentationState == .failure }
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.contentState, .stale)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
  }

  func testRetainedRefreshAndFailureKeepReadOnlyIntentsWithoutMutationAuthority() async throws {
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
      session.changesPaneUpdates.last?.changesPane?.phase == .refreshing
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
    XCTAssertFalse(
      model.consumeRendererIntent(
        .invokeFileAction(DiffFileActionIntent(actionID: actionID)), identity: retainedIdentity))

    harness.failNext()
    await harness.waitUntil { model.presentationState == .failure }
    XCTAssertTrue(
      model.consumeRendererIntent(
        .navigate(DiffNavigationIntent(target: .previousHunk)), identity: retainedIdentity))
    XCTAssertTrue(model.consumeRendererIntent(copy, identity: retainedIdentity))
    await harness.waitUntil { harness.copiedText.count == 2 }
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
      with: harness.snapshot(generation: 2, paths: ["One.swift", "Three.swift"]))
    await harness.waitUntil { model.generation == 2 && model.presentationState == .ready }
    XCTAssertEqual(model.context.selectedFile, "Three.swift")
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.last?.fileRail?.selectedPath?
        .rawValue,
      "Three.swift")

    model.refresh()
    await harness.waitForAcquisitionCount(3)
    harness.completeNext(with: harness.snapshot(generation: 3, paths: ["One.swift"]))
    await harness.waitUntil { model.generation == 3 && model.presentationState == .ready }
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
      generation: 2, paths: ["One.swift"], includeStageAction: true,
      stagedState: .unstaged, lane: .unstaged)
    harness.completeNext(with: refreshed)
    await harness.waitUntil { model.generation == 2 && model.presentationState == .ready }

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
    await harness.waitForMutationCount(2)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [true, true])

    harness.completeMutation(at: 0)
    await harness.waitForAcquisitionCount(2)
    XCTAssertEqual(harness.acquisitionRequests[1].pendingOperations.map(\.paths), [[rows[1].path]])
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.isPending), [false, true])
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[0].stageActionID)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows[1].stageActionID)

    harness.completeNext(
      with: harness.snapshot(
        generation: 2, paths: ["One.swift", "Two.swift"], includeStageAction: true))
    await harness.waitUntil {
      model.generation == 2 && model.lastSafeDocument?.generation == 2
        && model.presentationState == .pending
    }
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
      model.presentationState == .failure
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

@MainActor
final class ChangesPaneRuntimeHarness {
  let sessionFactory = ChangesPaneRuntimeSessionFactory()
  private(set) var refreshedRepoRoots: [String] = []
  private(set) var acquiredModes: [GitChangesDiffSourceMode] = []
  private(set) var mutatedRepoRoots: [String] = []
  private(set) var acquisitionRequests: [GitChangesDiffRequest] = []
  let capturedAcquisitionProbe = CapturedDiffAcquisitionProbe()
  var capturedAcquisitionRequests: [GitCapturedDiffRequest] { capturedAcquisitionProbe.requests }
  private(set) var fileAcquisitionRequests: [(GitChangesDiffRequest, RepositoryRelativePath)] = []
  private(set) var copiedText: [String] = []
  var mutationCompletion = GitOperationCompletion(refreshDomains: [.status])
  private(set) var fileActionFailureCount = 0
  private(set) var acquisitionFailureCount = 0
  private(set) var diagnostics: [ChangesPaneRuntimeDiagnostic] = []
  private(set) var capturedReadOutcomes: [CapturedChangesUserReadOutcome] = []
  private(set) var mutationOperationIDs: [GitOperationID] = []
  private(set) var submittedRefreshEffects: [GitRepositoryRefreshEffect] = []
  private(set) var sharedMutationPreparationCount = 0
  private var nextRefreshError: GitContractError?
  private var acquisitionContinuations: [CheckedContinuation<GitChangesDiffSnapshot, any Error>?] =
    []
  private var fileAcquisitionContinuations: [CheckedContinuation<DiffFile, any Error>?] = []
  private var mutationContinuations: [CheckedContinuation<Void, any Error>?] = []
  private var sharedRefreshRuntime: ChangesPaneSharedRefreshRuntimeProbe?

  func makeModel(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    selectedFile: String? = nil,
    stagedPaths: Set<String> = [],
    capturedSource: CapturedDiffSource = .workingTree(.workingTree),
    initialUserReadIntent: CapturedChangesUserReadIntent? = nil,
    sharedRefresh: Bool = false,
    validateCapturedContext: @escaping ChangesPaneRuntimeDependencies.CapturedContextValidation = {
      _ in true
    },
    resolveCurrentStashEntry:
      @escaping ChangesPaneRuntimeDependencies.CurrentStashEntryResolution = { _, objectID, _ in
        GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "captured")
      },
    submitSharedRefresh: ChangesPaneRuntimeDependencies.SubmitSharedRefresh? = nil
  ) -> ChangesPaneRuntimeModel {
    let handle = DiffRendererRuntimeHandle(
      paneID: "changes-pane", sessionFactory: sessionFactory)
    let context = ChangesPaneContext(
      repoRoot: repoRoot,
      repositoryID: repositoryID,
      sourceWorkspaceID: "workspace",
      sourceWorkspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      selectedFile: selectedFile,
      capturedSource: capturedSource)
    let bridge: ChangesPaneSharedRefreshBridge?
    if sharedRefresh {
      let runtime = ChangesPaneSharedRefreshRuntimeProbe(
        prepareForMutation: { [weak self] in
          self?.sharedMutationPreparationCount += 1
        }
      )
      let value = ChangesPaneSharedRefreshBridge()
      value.bind(runtime)
      sharedRefreshRuntime = runtime
      bridge = value
    } else {
      bridge = nil
    }
    return ChangesPaneRuntimeModel(
      paneContentID: "changes-pane",
      capturedContext: context,
      handle: handle,
      initialUserReadIntent: initialUserReadIntent,
      dependencies: ChangesPaneRuntimeDependencies(
        refreshStatus: { [weak self] repoRoot, _ in
          await MainActor.run { self?.refreshedRepoRoots.append(repoRoot) }
          let error = await MainActor.run { self?.takeNextRefreshError() }
          if let error { throw error }
          return Self.repositorySnapshot(repoRoot: repoRoot, stagedPaths: stagedPaths)
        },
        acquireDiff: { [weak self] request in
          await MainActor.run {
            self?.acquiredModes.append(request.sourceMode)
            self?.acquisitionRequests.append(request)
          }
          return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in
              self?.acquisitionContinuations.append(continuation)
            }
          }
        },
        acquireCapturedDiff: capturedAcquisitionProbe.acquire,
        validateCapturedContext: validateCapturedContext,
        resolveCurrentStashEntry: resolveCurrentStashEntry,
        acquireFileDiff: { [weak self] request, path in
          await MainActor.run { self?.fileAcquisitionRequests.append((request, path)) }
          return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in
              self?.fileAcquisitionContinuations.append(continuation)
            }
          }
        },
        mutateFile: { [weak self] action, operationID, _ in
          await MainActor.run {
            self?.mutatedRepoRoots.append(action.repoRoot)
            self?.mutationOperationIDs.append(operationID)
          }
          try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor [weak self] in self?.mutationContinuations.append(continuation) }
          }
          return await MainActor.run { self?.mutationCompletion ?? GitOperationCompletion(refreshDomains: [.status]) }
        },
        sharedRefreshBridge: bridge,
        submitSharedRefresh: { [weak self] repositoryID, effect in
          self?.submittedRefreshEffects.append(effect)
          await submitSharedRefresh?(repositoryID, effect)
        },
        copyText: { [weak self] text in
          Task { @MainActor in self?.copiedText.append(text) }
          return true
        },
        recordFileActionFailure: { [weak self] in
          Task { @MainActor in self?.fileActionFailureCount += 1 }
        },
        recordAcquisitionFailure: { [weak self] in
          Task { @MainActor in self?.acquisitionFailureCount += 1 }
        },
        recordCapturedUserRead: { [weak self] outcome in
          Task { @MainActor in self?.capturedReadOutcomes.append(outcome) }
        },
        recordDiagnostic: { [weak self] diagnostic in
          Task { @MainActor in self?.diagnostics.append(diagnostic) }
        }
      ))
  }

  func failNextRefresh(with error: GitContractError) {
    nextRefreshError = error
  }

  private func takeNextRefreshError() -> GitContractError? {
    defer { nextRefreshError = nil }
    return nextRefreshError
  }

  func snapshot(
    generation: Int,
    paths: [String],
    includeStageAction: Bool = false,
    includeUnstageAction: Bool = false,
    stagedState: DiffFileRailStagedState = .unstaged,
    lane: DiffLaneIdentity? = nil,
    classification: GitChangesDiffSnapshotClassification = .complete,
    loadState: DiffFileLoadState? = nil
  ) -> GitChangesDiffSnapshot {
    let request = acquisitionRequests.first { $0.generation == generation }!
    let rows = paths.enumerated().map { index, value in
      let stageActionID =
        includeStageAction
        ? try! DiffOpaqueActionID("stage-\(generation)-\(index)") : nil
      let unstageActionID =
        includeUnstageAction
        ? try! DiffOpaqueActionID("unstage-\(generation)-\(index)") : nil
      let requestPending =
        acquisitionRequests.first { $0.generation == generation }?
        .pendingOperations.contains { $0.paths.contains(RepositoryRelativePath(rawValue: value)!) }
        ?? false
      return try! DiffFileRailRow(
        rowID: "row-\(generation)-\(index)",
        path: RepositoryRelativePath(rawValue: value)!,
        status: Self.diffStatus(for: value),
        stagedState: stagedState,
        additions: 1,
        deletions: 0,
        isConflicted: false,
        isPending: requestPending,
        contentState: .current,
        stageActionID: stageActionID,
        unstageActionID: unstageActionID)
    }
    let files = paths.enumerated().map { index, path in
      DiffFile(
        fileID: "file-\(generation)-\(index)", displayPath: path, oldDisplayPath: nil,
        status: Self.diffStatus(for: path), stats: DiffStats(additions: 1, deletions: 0),
        language: "swift",
        isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [],
        hunks: loadState == nil
          ? [
            DiffHunk(
              hunkID: "hunk-\(generation)-\(index)", header: "@@ -1 +1 @@",
              oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: 1),
              lines: [
                DiffLine(
                  lineID: "line-\(generation)-\(index)", kind: .addition, oldLineNumber: nil,
                  newLineNumber: 1, content: "line \(index)")
              ])
          ] : nil, fallback: nil, lane: lane, loadState: loadState)
    }
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-changes",
      generation: generation,
      files: files,
      summary: DiffDocumentSummary(filesChanged: paths.count, additions: paths.count, deletions: 0),
      renderPolicy: GitChangesDiffService.defaultRenderPolicy,
      capabilities: .disabled,
      fileRail: try! DiffFileRailSnapshot(rows: rows))
    var actions: [DiffOpaqueActionID: GitChangesFileAction] = [:]
    for row in rows {
      guard let actionID = row.stageActionID ?? row.unstageActionID else { continue }
      let operation: GitChangesFileActionOperation =
        row.stageActionID == actionID ? .stage : .unstage
      actions[actionID] = GitChangesFileAction(
        actionID: actionID,
        operation: operation,
        repoRoot: request.repoRoot,
        paneContentID: "changes-pane",
        documentID: document.documentID,
        generation: generation,
        path: row.path,
        relatedPaths: [row.path],
        status: Self.gitStatus(for: row.path.rawValue, stagedState: stagedState),
        pendingOperationID: acquisitionRequests.first { $0.generation == generation }?
          .pendingOperations.first { $0.paths.contains(row.path) }?.operationID,
        isPending: row.isPending,
        isEligible: !row.isPending)
    }
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot,
      repositoryID: request.repositoryID,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: GitChangesStatusIdentity("status-\(generation)"),
      classification: classification,
      document: document,
      fileActionsByID: actions)
  }

  func identity(generation: Int) -> DiffRendererIdentity {
    let request = acquisitionRequests.first { $0.generation == generation }!
    return DiffRendererIdentity(
      requestID: request.requestID.rawValue,
      paneID: request.paneContentID.rawValue,
      documentID: request.documentID,
      generation: request.generation)
  }

  func fallbackSnapshot(
    generation: Int,
    paths: [String],
    fallbackReason: String = "Aggregate fallback"
  ) -> GitChangesDiffSnapshot {
    let snapshot = snapshot(generation: generation, paths: paths)
    let document = DiffDocument(
      documentID: snapshot.document.documentID,
      sourceKey: snapshot.document.sourceKey,
      generation: snapshot.document.generation,
      files: [
        DiffFile(
          fileID: "fallback-\(generation)", displayPath: "Fallback", oldDisplayPath: nil,
          status: .unknown, stats: DiffStats(additions: 0, deletions: 0), language: nil,
          isBinary: false, isGenerated: false, sizeClass: .unrenderable,
          sizeReasons: [], hunks: nil,
          fallback: .metadataOnly(reason: fallbackReason))
      ],
      summary: snapshot.document.summary,
      renderPolicy: snapshot.document.renderPolicy,
      capabilities: snapshot.document.capabilities,
      fileRail: snapshot.document.fileRail)
    return GitChangesDiffSnapshot(
      repoRoot: snapshot.repoRoot, sourceMode: snapshot.sourceMode,
      requestID: snapshot.requestID, statusIdentity: snapshot.statusIdentity,
      classification: snapshot.classification, document: document,
      fileActionsByID: snapshot.fileActionsByID)
  }

  func waitForAcquisitionCount(_ count: Int) async {
    while acquisitionContinuations.count < count { await Task.yield() }
  }

  func completeNext(with snapshot: GitChangesDiffSnapshot) {
    guard let index = acquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    complete(at: index, with: snapshot)
  }

  func complete(at index: Int, with snapshot: GitChangesDiffSnapshot) {
    acquisitionContinuations[index]?.resume(returning: snapshot)
    acquisitionContinuations[index] = nil
  }

  func waitForFileAcquisitionCount(_ count: Int) async {
    while fileAcquisitionContinuations.count < count { await Task.yield() }
  }

  func completeNextFile(with result: Result<DiffFile, any Error>) {
    guard let index = fileAcquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    fileAcquisitionContinuations[index]?.resume(with: result)
    fileAcquisitionContinuations[index] = nil
  }

  func failNext(with error: Error = GitChangesDiffError.commandFailed) {
    guard let index = acquisitionContinuations.firstIndex(where: { $0 != nil }) else { return }
    acquisitionContinuations[index]?.resume(throwing: error)
    acquisitionContinuations[index] = nil
  }

  func completeMutation(at index: Int = 0) {
    mutationContinuations[index]?.resume(returning: ())
    mutationContinuations[index] = nil
  }

  func failMutation(at index: Int = 0) {
    mutationContinuations[index]?.resume(throwing: GitChangesDiffError.commandFailed)
    mutationContinuations[index] = nil
  }

  func cancelAll() {
    for index in acquisitionContinuations.indices {
      acquisitionContinuations[index]?.resume(throwing: CancellationError())
      acquisitionContinuations[index] = nil
    }
    for index in fileAcquisitionContinuations.indices {
      fileAcquisitionContinuations[index]?.resume(throwing: CancellationError())
      fileAcquisitionContinuations[index] = nil
    }
    capturedAcquisitionProbe.cancelAll()
    for index in mutationContinuations.indices {
      mutationContinuations[index]?.resume(throwing: CancellationError())
      mutationContinuations[index] = nil
    }
  }

  func waitForMutation() async {
    await waitForMutationCount(1)
  }

  func waitForMutationCount(_ count: Int) async {
    while mutationContinuations.count < count { await Task.yield() }
  }

  nonisolated private static func repositorySnapshot(
    repoRoot: String,
    stagedPaths: Set<String>
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "repo",
      workingTree: GitWorkingTreeSnapshot(
        changedFiles: [
          GitChangedFile(
            path: "One.swift", status: .modified,
            stagedState: stagedPaths.contains("One.swift") ? .modified : .none,
            unstagedState: stagedPaths.contains("One.swift") ? .none : .modified),
          GitChangedFile(path: "Two.swift", status: .untracked, unstagedState: .untracked),
        ]),
      availability: GitRepositoryAvailability(state: .available))
  }

  func statusSnapshot(repoRoot: String) -> GitRepositorySnapshot {
    Self.repositorySnapshot(repoRoot: repoRoot, stagedPaths: [])
  }

  nonisolated private static func diffStatus(for path: String) -> DiffFileStatus {
    path == "Two.swift" ? .added : .modified
  }

  nonisolated private static func gitStatus(
    for path: String,
    stagedState: DiffFileRailStagedState
  ) -> GitChangedFile {
    if path == "Two.swift" {
      return GitChangedFile(path: path, status: .untracked, unstagedState: .untracked)
    }
    return GitChangedFile(
      path: path,
      status: .modified,
      stagedState: stagedState == .staged ? .modified : .none,
      unstagedState: stagedState == .staged ? .none : .modified)
  }
}
