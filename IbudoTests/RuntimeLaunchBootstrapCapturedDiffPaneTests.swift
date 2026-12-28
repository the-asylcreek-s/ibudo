import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapCapturedDiffPaneTests: XCTestCase {
  func testUserReadIntentRecordsOnlyTerminalExactCapturedSuccess() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("1010101010101010101010101010101010101010")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID),
      initialUserReadIntent: userReadIntent(actionID: "git.open_commit_diff", sourceKind: "commit")
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    XCTAssertEqual(harness.capturedReadOutcomes, [])

    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Exact.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    await harness.waitUntil { harness.capturedReadOutcomes.count == 1 }

    XCTAssertEqual(harness.capturedReadOutcomes.count, 1)
    XCTAssertEqual(harness.capturedReadOutcomes.first?.result, .succeeded)
    XCTAssertNil(harness.capturedReadOutcomes.first?.diagnosticCode)
  }

  func testUserReadIntentRecordsCapturedFailureWithoutSuccess() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("2020202020202020202020202020202020202020")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .stash(ref: "stash@{0}", objectID: objectID),
      initialUserReadIntent: userReadIntent(actionID: "git.open_stash_diff", sourceKind: "stash")
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.failNextCaptured(with: .commandFailure)
    await harness.waitUntil { model.presentationState == .failure }
    await harness.waitUntil { harness.capturedReadOutcomes.count == 1 }

    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.failed])
    XCTAssertEqual(
      harness.capturedReadOutcomes.first?.diagnosticCode,
      "git_captured_diff_command_failed"
    )
  }

  func testAutomaticRestoreCapturedReadRecordsNoUserOutcome() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("3030303030303030303030303030303030303030")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Restored.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    XCTAssertEqual(harness.capturedReadOutcomes, [])
  }

  func testManualCapturedRefreshCreatesFreshCommitReadEvidence() async throws {
    let harness = DiffPaneRuntimeHarness()
    let repoRoot = "/private/captured/repository"
    let objectID = try GitObjectID("3131313131313131313131313131313131313131")
    let model = harness.makeModel(
      repoRoot: repoRoot,
      capturedSource: .commit(objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Automatic.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertEqual(harness.capturedReadOutcomes, [])

    for expectedCount in 2...3 {
      model.refresh()
      try await harness.waitForCapturedAcquisitionCount(expectedCount)
      let request = try XCTUnwrap(harness.capturedAcquisitionRequests.last)
      harness.completeNextCaptured(
        with: harness.capturedSnapshot(generation: request.generation, paths: ["Manual.swift"]))
      await harness.waitUntil { harness.capturedReadOutcomes.count == expectedCount - 1 }
    }

    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.succeeded, .succeeded])
    XCTAssertEqual(harness.capturedReadOutcomes.map(\.intent.sourceKind), ["commit", "commit"])
    XCTAssertEqual(
      harness.capturedReadOutcomes.map(\.intent.actionID),
      [ActionID("git.open_commit_diff"), ActionID("git.open_commit_diff")]
    )
    XCTAssertEqual(Set(harness.capturedReadOutcomes.map(\.requestID)).count, 2)
    XCTAssertNotEqual(
      harness.capturedReadOutcomes.first?.intent.startedAt,
      harness.capturedReadOutcomes.last?.intent.startedAt
    )
    assertPrivateCapturedReadEvidence(
      harness.capturedReadOutcomes,
      excludes: [repoRoot, objectID.rawValue, "Automatic.swift", "Manual.swift"]
    )
  }

  func testRestoredCapturedRetryCreatesFreshStashFailureEvidence() async throws {
    let harness = DiffPaneRuntimeHarness()
    let repoRoot = "/private/restored/repository"
    let selector = "stash@{17}"
    let subject = "private stash subject"
    let objectID = try GitObjectID("3232323232323232323232323232323232323232")
    let model = harness.makeModel(
      repoRoot: repoRoot,
      capturedSource: .stash(ref: selector, objectID: objectID),
      resolveCurrentStashEntry: { _, objectID, _ in
        GitStashEntry(ref: selector, index: 17, objectID: objectID, subject: subject)
      }
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.failNextCaptured(with: .commandFailure)
    await harness.waitUntil { model.presentationState == .failure }
    XCTAssertEqual(harness.capturedReadOutcomes, [])

    for expectedCount in 2...3 {
      model.retry()
      try await harness.waitForCapturedAcquisitionCount(expectedCount)
      harness.failNextCaptured(with: .commandFailure)
      await harness.waitUntil { harness.capturedReadOutcomes.count == expectedCount - 1 }
    }

    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.failed, .failed])
    XCTAssertEqual(harness.capturedReadOutcomes.map(\.intent.sourceKind), ["stash", "stash"])
    XCTAssertEqual(
      harness.capturedReadOutcomes.map(\.intent.actionID),
      [ActionID("git.open_stash_diff"), ActionID("git.open_stash_diff")]
    )
    XCTAssertEqual(Set(harness.capturedReadOutcomes.map(\.requestID)).count, 2)
    XCTAssertNotEqual(
      harness.capturedReadOutcomes.first?.intent.startedAt,
      harness.capturedReadOutcomes.last?.intent.startedAt
    )
    assertPrivateCapturedReadEvidence(
      harness.capturedReadOutcomes,
      excludes: [
        repoRoot, selector, objectID.rawValue, subject, "private message", "private patch",
      ]
    )
  }

  func testUserReadIntentRecordsCancellationAfterExactAcquisitionStarts() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("4040404040404040404040404040404040404040")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID),
      initialUserReadIntent: userReadIntent(actionID: "git.open_commit_diff", sourceKind: "commit")
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    model.cancel()
    harness.cancelAll()
    await harness.waitUntil { harness.capturedReadOutcomes.count == 1 }

    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.cancelled])
    XCTAssertEqual(
      harness.capturedReadOutcomes.first?.diagnosticCode,
      "git_captured_diff_cancelled"
    )
  }

  private func userReadIntent(
    actionID: String,
    sourceKind: String
  ) -> CapturedDiffUserReadIntent {
    CapturedDiffUserReadIntent(
      actionID: ActionID(actionID),
      sourceKind: sourceKind,
      opaqueSourceFingerprint: "opaque-source",
      repositoryIdentity: "opaque-repository",
      surfaceReceipt: "tab:pane",
      contextGeneration: 1
    )
  }

  private func assertPrivateCapturedReadEvidence(
    _ outcomes: [CapturedDiffUserReadOutcome],
    excludes forbiddenValues: [String]
  ) {
    let evidence = String(describing: outcomes)
    forbiddenValues.forEach { XCTAssertFalse(evidence.contains($0)) }
  }

  func testCapturedCommitUsesExactReadOnlyAcquisitionAndRefreshesSameObject() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    XCTAssertEqual(harness.refreshedRepoRoots, [])
    XCTAssertEqual(
      harness.capturedAcquisitionRequests.first?.source,
      .commit(objectID: objectID)
    )
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }

    // A commit pane switches back to Uncommitted in place.
    XCTAssertTrue(model.isActionAvailable(.showUncommitted))
    XCTAssertTrue(model.isActionAvailable(.showBranchChanges))
    XCTAssertTrue(model.isActionAvailable(.toggleAllFiles))
    XCTAssertFalse(model.isActionAvailable(.stageSelectedFile))
    XCTAssertFalse(model.isActionAvailable(.unstageSelectedFile))
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.last?.diffPane?.capturedSource,
      .commit(objectID: objectID)
    )

    model.refresh()
    try await harness.waitForCapturedAcquisitionCount(2)
    XCTAssertEqual(
      harness.capturedAcquisitionRequests.map(\.source),
      [.commit(objectID: objectID), .commit(objectID: objectID)]
    )
  }

  func testListedCapturedFilesLoadOnDemandAndAnOversizedFileFallsBack() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("cccccccccccccccccccccccccccccccccccccccc")
    let model = harness.makeModel(repoRoot: "/captured/repo", capturedSource: .commit(objectID: objectID))
    defer {
      model.cancel()
      harness.cancelAll()
    }
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["One.swift", "Two.swift"], unloaded: true))
    await harness.waitUntil { model.presentationState == .ready }
    func file(_ path: String) -> DiffFile? { model.lastSafeDocument?.files.first { $0.displayPath == path } }
    let listedID = try XCTUnwrap(file("One.swift")?.fileID)

    XCTAssertTrue(model.requestFileDiff(try XCTUnwrap(RepositoryRelativePath(rawValue: "One.swift"))))
    XCTAssertEqual(file("One.swift")?.loadState, .loading)
    try await harness.waitForCapturedAcquisitionCount(2)
    XCTAssertEqual(harness.capturedAcquisitionRequests.last?.path?.rawValue, "One.swift")
    XCTAssertEqual(harness.capturedAcquisitionRequests.last?.source, .commit(objectID: objectID))
    harness.completeNextCaptured(with: harness.capturedSnapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { file("One.swift")?.loadState == nil }
    XCTAssertEqual(file("One.swift")?.fileID, listedID)
    XCTAssertEqual(file("One.swift")?.hunks, [])
    XCTAssertEqual(file("Two.swift")?.loadState, .unloaded)

    XCTAssertTrue(model.requestFileDiff(try XCTUnwrap(RepositoryRelativePath(rawValue: "Two.swift"))))
    try await harness.waitForCapturedAcquisitionCount(3)
    harness.failNextCaptured(with: .outputBound)
    await harness.waitUntil { file("Two.swift")?.loadState == nil }
    XCTAssertEqual(file("Two.swift")?.fallback, .metadataOnly(reason: "sidebar_preview_limit"))
    XCTAssertEqual(model.presentationState, .ready)
  }

  /// A refresh drops in-flight file reads back to unloaded; a live read the transport cancels fails visibly,
  /// so the renderer doesn't wait on it forever.
  func testCapturedFileReadsNeverStayLoading() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("dddddddddddddddddddddddddddddddddddddddd")
    let model = harness.makeModel(repoRoot: "/captured/repo", capturedSource: .commit(objectID: objectID))
    defer {
      model.cancel()
      harness.cancelAll()
    }
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["One.swift", "Two.swift"], unloaded: true))
    await harness.waitUntil { model.presentationState == .ready }
    func file(_ path: String) -> DiffFile? { model.lastSafeDocument?.files.first { $0.displayPath == path } }
    let one = try XCTUnwrap(RepositoryRelativePath(rawValue: "One.swift"))

    XCTAssertTrue(model.requestFileDiff(one))
    try await harness.waitForCapturedAcquisitionCount(2)
    harness.failNextCaptured(with: .cancelled)
    await harness.waitUntil { file("One.swift")?.loadState == nil }
    XCTAssertEqual(file("One.swift")?.fallback, .unavailable(reason: "git_diff_file_acquisition_failed"))

    XCTAssertTrue(model.requestFileDiff(try XCTUnwrap(RepositoryRelativePath(rawValue: "Two.swift"))))
    try await harness.waitForCapturedAcquisitionCount(3)
    XCTAssertEqual(file("Two.swift")?.loadState, .loading)
    model.refresh()
    XCTAssertEqual(file("Two.swift")?.loadState, .unloaded)
  }

  func testCapturedSourceFailureRetainsLastSafeDocumentWithoutRetargeting() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .stash(ref: "stash@{3}", objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    XCTAssertFalse(model.isActionAvailable(.toggleAllFiles))
    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertTrue(model.isActionAvailable(.toggleAllFiles))
    XCTAssertFalse(model.isActionAvailable(.showBranchChanges))
    let retainedDocumentID = model.lastSafeDocument?.documentID

    model.refresh()
    try await harness.waitForCapturedAcquisitionCount(2)
    harness.failNextCaptured(with: .objectUnavailable)
    await harness.waitUntil { model.presentationState == .unavailable }

    XCTAssertEqual(model.lastSafeDocument?.documentID, retainedDocumentID)
    XCTAssertEqual(
      model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue),
      ["Retained.swift"]
    )
    XCTAssertEqual(
      harness.capturedAcquisitionRequests.map(\.source),
      [.stash(objectID: objectID), .stash(objectID: objectID)]
    )
  }

  func testRejectedRestoredContextDoesNotAcquireCapturedDiff() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("cccccccccccccccccccccccccccccccccccccccc")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID),
      validateCapturedContext: { _ in false }
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitUntil { model.presentationState == .unavailable }

    XCTAssertEqual(harness.capturedAcquisitionRequests, [])
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_captured_source_unavailable")
  }

  func testInitialUnavailableCapturedProjectionRecordsEachUserReadAgainstItsOwnRequest()
    async throws
  {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("abababababababababababababababababababab")
    var capturedContextIsValid = false
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .commit(objectID: objectID),
      initialUserReadIntent: userReadIntent(
        actionID: "git.open_commit_diff",
        sourceKind: "commit"
      ),
      validateCapturedContext: { _ in capturedContextIsValid }
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    let firstUnavailable = try await waitForProjection(
      "initial unavailable captured projection",
      in: harness
    ) {
      $0.diffPane?.phase == .unavailable
        && $0.diffPane?.capabilities.canRetry == true
    }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let firstIdentity = try XCTUnwrap(session.renderedIdentities.last)
    XCTAssertEqual(firstUnavailable.diffPane?.requestID, firstIdentity.requestID)

    XCTAssertTrue(
      model.consumeRendererIntent(.retryDiffPane, identity: firstIdentity)
    )
    XCTAssertFalse(
      model.consumeRendererIntent(.retryDiffPane, identity: firstIdentity)
    )
    let secondIdentity = try await waitForRenderedIdentity(
      differentFrom: firstIdentity,
      label: "newer unavailable captured identity",
      in: harness
    )
    _ = try await waitForProjection(
      "newer unavailable captured projection",
      in: harness
    ) {
      $0.diffPane?.phase == .unavailable
        && $0.diffPane?.requestID == secondIdentity.requestID
    }
    await harness.waitUntil { harness.capturedReadOutcomes.count == 2 }
    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.failed, .failed])
    XCTAssertEqual(
      harness.capturedReadOutcomes.map(\.diagnosticCode),
      ["git_captured_source_unavailable", "git_captured_source_unavailable"]
    )
    XCTAssertEqual(
      Set(harness.capturedReadOutcomes.map(\.requestID)).count,
      2
    )
    if harness.capturedReadOutcomes.count == 2 {
      XCTAssertNotEqual(
        harness.capturedReadOutcomes[0].intent.startedAt,
        harness.capturedReadOutcomes[1].intent.startedAt
      )
    }

    XCTAssertFalse(
      model.consumeRendererIntent(.retryDiffPane, identity: firstIdentity)
    )
    capturedContextIsValid = true
    XCTAssertTrue(
      model.consumeRendererIntent(.retryDiffPane, identity: secondIdentity)
    )
    try await harness.waitForCapturedAcquisitionCount(1)
    let request = try XCTUnwrap(harness.capturedAcquisitionRequests.last)
    XCTAssertEqual(request.source, .commit(objectID: objectID))
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: request.generation, paths: ["Exact.swift"])
    )
    await harness.waitUntil { model.presentationState == .ready }
    await harness.waitUntil { harness.capturedReadOutcomes.count == 3 }

    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue), ["Exact.swift"])
    XCTAssertEqual(harness.capturedReadOutcomes.map(\.result), [.failed, .failed, .succeeded])
    XCTAssertEqual(Set(harness.capturedReadOutcomes.map(\.requestID)).count, 3)
  }

  func testSuccessfulStashRefreshRenumbersDescriptorForSameObject() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("dddddddddddddddddddddddddddddddddddddddd")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .stash(ref: "stash@{3}", objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.acceptCapturedRepositoryRefresh(
      repositorySnapshot(
        repositoryID: model.context.repositoryID,
        stashes: [
          GitStashEntry(ref: "stash@{1}", index: 1, objectID: objectID, subject: "same")
        ]
      ),
      slices: [.stash]
    )

    XCTAssertEqual(
      model.context.capturedSource,
      .stash(ref: "stash@{1}", objectID: objectID)
    )
  }

  func testRenumberedDescriptorKeepsTheRepositoryIdentity() throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("dddddddddddddddddddddddddddddddddddddddd")
    let repository = GitRepositoryID(root: "/captured/repo", endpoint: .ssh(.testProfile(address: "remote")))
    let model = harness.makeModel(
      repoRoot: repository.root, repositoryID: repository,
      capturedSource: .stash(ref: "stash@{3}", objectID: objectID))
    defer {
      model.cancel()
      harness.cancelAll()
    }
    let renumbered = DiffPaneContext(
      repoRoot: repository.root, repositoryID: repository,
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "terminal",
      capturedSource: .stash(ref: "stash@{1}", objectID: objectID))

    let next = model.contextWithUpdatedCapturedDescriptor(from: renumbered)

    XCTAssertEqual(next.capturedSource, .stash(ref: "stash@{1}", objectID: objectID))
    XCTAssertEqual(next.repositoryID, repository)
  }

  func testSuccessfulStashAbsenceRetainsLastSafeAndRetriesFromCurrentProjection() async throws {
    let harness = DiffPaneRuntimeHarness()
    let objectID = try GitObjectID("eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      capturedSource: .stash(ref: "stash@{2}", objectID: objectID)
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let readyIdentity = try XCTUnwrap(session.renderedIdentities.last)

    model.refresh()
    XCTAssertFalse(model.consumeRendererIntent(.retryDiffPane, identity: readyIdentity))
    try await harness.waitForCapturedAcquisitionCount(2)
    XCTAssertEqual(session.renderedIdentities.last, readyIdentity)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.ownsPresentation(identity: readyIdentity))
    let retainedDocument = try XCTUnwrap(model.lastSafeDocument)
    let lateSnapshot = harness.capturedSnapshot(generation: 1, paths: ["Late.swift"])
    session.suspendNextRender()
    model.acceptCapturedRepositoryRefresh(
      repositorySnapshot(repositoryID: model.context.repositoryID),
      slices: [.stash]
    )
    await session.waitUntilRenderSuspends()
    XCTAssertFalse(model.consumeRendererIntent(.retryDiffPane, identity: readyIdentity))
    session.resumeSuspendedRender()
    let unavailable = try await waitForProjection(
      "accepted stash absence",
      in: harness
    ) {
      $0.diffPane?.phase == .unavailable
    }
    XCTAssertEqual(unavailable.documentID, retainedDocument.documentID)
    XCTAssertEqual(unavailable.fileRail, retainedDocument.fileRail)
    XCTAssertEqual(
      unavailable.diffPane?.failure,
      DiffPaneFailureProjection(
        message: "The captured source is unavailable.",
        diagnosticCode: "git_captured_source_unavailable"
      )
    )
    let unavailableIdentity = try XCTUnwrap(session.renderedIdentities.last)
    await harness.waitUntil {
      model.presentedCapturedProjectionIdentity == unavailableIdentity
        && model.presentedCapturedAcquisitionGeneration == model.generation
    }
    XCTAssertTrue(model.consumeRendererIntent(.retryDiffPane, identity: unavailableIdentity))
    try await harness.waitForCapturedAcquisitionCount(3)
    XCTAssertEqual(
      harness.capturedAcquisitionRequests.last?.source,
      .stash(objectID: objectID)
    )
    harness.completeNextCaptured(with: lateSnapshot)
    try await Task.sleep(for: .milliseconds(20))

    XCTAssertEqual(
      model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue),
      ["Retained.swift"]
    )
    let retryRequest = try XCTUnwrap(harness.capturedAcquisitionRequests.last)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(
        generation: retryRequest.generation,
        paths: ["Reacquired.swift"]
      )
    )
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertEqual(
      model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue),
      ["Reacquired.swift"]
    )
  }

  func testStashRestoreAndRefreshTrackRenumberedSelectorForExactObject() async throws {
    let repo = try CapturedDiffPaneTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "old stash\n")
    try repo.git(["stash", "push", "-m", "old"])
    let objectID = try repo.objectID("stash@{0}")
    try repo.write("tracked.txt", "new stash\n")
    try repo.git(["stash", "push", "-m", "new"])
    let service = GitCapturedDiffService()
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: repo.root.path,
      capturedSource: .stash(ref: "stash@{0}", objectID: objectID),
      resolveCurrentStashEntry: service.currentStashEntry
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)

    XCTAssertEqual(model.context.capturedSource, .stash(ref: "stash@{1}", objectID: objectID))
    XCTAssertEqual(harness.capturedAcquisitionRequests.first?.source, .stash(objectID: objectID))

    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    try repo.write("tracked.txt", "newest stash\n")
    try repo.git(["stash", "push", "-m", "newest"])

    model.refresh()
    try await harness.waitForCapturedAcquisitionCount(2)

    XCTAssertEqual(model.context.capturedSource, .stash(ref: "stash@{2}", objectID: objectID))
    XCTAssertEqual(
      harness.capturedAcquisitionRequests.map(\.source),
      [.stash(objectID: objectID), .stash(objectID: objectID)]
    )
  }

  func testDroppedAddressableStashIsRejectedDuringRestoreWithoutAcquisition() async throws {
    let repo = try CapturedDiffPaneTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "captured\n")
    try repo.git(["stash", "push", "-m", "captured"])
    let objectID = try repo.objectID("stash@{0}")
    try repo.git(["stash", "drop", "stash@{0}"])
    try repo.git(["cat-file", "-e", "\(objectID.rawValue)^{commit}"])
    let service = GitCapturedDiffService()
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: repo.root.path,
      capturedSource: .stash(ref: "stash@{0}", objectID: objectID),
      resolveCurrentStashEntry: service.currentStashEntry
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitUntil { model.presentationState == .unavailable }

    XCTAssertEqual(harness.capturedAcquisitionRequests, [])
    XCTAssertNil(model.lastSafeDocument)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_captured_source_unavailable")
  }

  func testDroppedAddressableStashRefreshRetainsLastSafeAndPublishesUnavailableProjection()
    async throws
  {
    let repo = try CapturedDiffPaneTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "captured\n")
    try repo.git(["stash", "push", "-m", "captured"])
    let objectID = try repo.objectID("stash@{0}")
    let service = GitCapturedDiffService()
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(
      repoRoot: repo.root.path,
      capturedSource: .stash(ref: "stash@{0}", objectID: objectID),
      resolveCurrentStashEntry: service.currentStashEntry
    )
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    try await harness.waitForCapturedAcquisitionCount(1)
    harness.completeNextCaptured(
      with: harness.capturedSnapshot(generation: 1, paths: ["Retained.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    await model.refreshTask?.value
    await model.pendingProjectionTask?.value
    let renderedDocumentCount = try XCTUnwrap(
      harness.sessionFactory.sessions.first?.renderedDocuments.count)
    try repo.git(["stash", "drop", "stash@{0}"])
    try repo.git(["cat-file", "-e", "\(objectID.rawValue)^{commit}"])

    model.refresh()
    await harness.waitUntil { model.presentationState == .unavailable }
    let unavailableProjection = try await waitForProjection(
      "dropped stash unavailable projection",
      in: harness
    ) {
      $0.diffPane?.phase == .unavailable
    }

    XCTAssertEqual(harness.capturedAcquisitionRequests.count, 1)
    XCTAssertEqual(
      model.lastSafeDocument?.fileRail?.rows.map(\.path.rawValue),
      ["Retained.swift"]
    )
    XCTAssertEqual(
      harness.sessionFactory.sessions.first?.renderedDocuments.count,
      renderedDocumentCount + 1
    )
    XCTAssertEqual(unavailableProjection.diffPane?.phase, .unavailable)
  }

  private func repositorySnapshot(
    repositoryID: GitRepositoryID,
    stashes: [GitStashEntry] = []
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: "captured",
      stashes: stashes,
      availability: GitRepositoryAvailability(state: .available)
    )
  }

  private func waitForProjection(
    _ label: String,
    in harness: DiffPaneRuntimeHarness,
    matching predicate: @escaping @MainActor (DiffDocument) -> Bool
  ) async throws -> DiffDocument {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
      let session = harness.sessionFactory.sessions.first
      let projections = (session?.renderedDocuments ?? []) + (session?.diffPaneUpdates ?? [])
      if let projection = projections.last(where: predicate) {
        return projection
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw CapturedDiffWaitError.timedOut(label)
  }

  private func waitForRenderedIdentity(
    differentFrom previousIdentity: DiffRendererIdentity,
    label: String,
    in harness: DiffPaneRuntimeHarness
  ) async throws -> DiffRendererIdentity {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
      if let session = harness.sessionFactory.sessions.first,
        let identity = session.renderedIdentities.last(where: { $0 != previousIdentity })
      {
        return identity
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw CapturedDiffWaitError.timedOut(label)
  }
}

private enum CapturedDiffWaitError: Error {
  case timedOut(String)
}

private struct CapturedDiffPaneTemporaryGitRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-captured-runtime-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "ibudo@example.com"])
    try write("tracked.txt", "initial\n")
    try git(["add", "tracked.txt"])
    try git(["commit", "-m", "initial"])
  }

  func objectID(_ revision: String) throws -> GitObjectID {
    try GitObjectID(
      gitOutput(["rev-parse", "--verify", revision])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  func write(_ path: String, _ contents: String) throws {
    try Data(contents.utf8).write(to: root.appendingPathComponent(path))
  }

  func git(_ arguments: [String]) throws {
    _ = try gitOutput(arguments)
  }

  func gitOutput(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "CapturedDiffPaneTemporaryGitRepository",
        code: Int(process.terminationStatus),
        userInfo: [
          NSLocalizedDescriptionKey:
            String(
              data: stderr.fileHandleForReading.readDataToEndOfFile(),
              encoding: .utf8
            ) ?? "Git command failed."
        ]
      )
    }
    return String(
      data: stdout.fileHandleForReading.readDataToEndOfFile(),
      encoding: .utf8
    ) ?? ""
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

@MainActor
final class CapturedDiffAcquisitionProbe {
  private(set) var requests: [GitCapturedDiffRequest] = []
  private var continuations: [CheckedContinuation<GitCapturedDiffSnapshot, any Error>?] = []

  func acquire(_ request: GitCapturedDiffRequest) async throws -> GitCapturedDiffSnapshot {
    requests.append(request)
    return try await withCheckedThrowingContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func waitForCount(_ count: Int) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while continuations.count < count {
      guard ContinuousClock.now < deadline else {
        throw CapturedDiffWaitError.timedOut("captured acquisition count \(count)")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  func completeNext(with snapshot: GitCapturedDiffSnapshot) {
    guard let index = continuations.firstIndex(where: { $0 != nil }) else { return }
    continuations[index]?.resume(returning: snapshot)
    continuations[index] = nil
  }

  func failNext(with error: GitCapturedDiffError) {
    guard let index = continuations.firstIndex(where: { $0 != nil }) else { return }
    continuations[index]?.resume(throwing: error)
    continuations[index] = nil
  }

  func snapshot(generation: Int, paths: [String], unloaded: Bool = false) -> GitCapturedDiffSnapshot {
    let request = requests.last { $0.generation == generation }!
    let rows = paths.enumerated().map { index, path in
      try! DiffFileRailRow(
        rowID: "captured-\(generation)-\(index)",
        path: RepositoryRelativePath(rawValue: path)!,
        status: status(for: path),
        stagedState: .unstaged,
        additions: 1,
        deletions: 0,
        isConflicted: false,
        isPending: false,
        contentState: .current,
        stageActionID: nil,
        unstageActionID: nil
      )
    }
    let files = paths.enumerated().map { index, path in
      DiffFile(
        fileID: "captured-file-\(generation)-\(index)",
        displayPath: path,
        oldDisplayPath: nil,
        status: status(for: path),
        stats: DiffStats(additions: 1, deletions: 0),
        language: "swift",
        isBinary: false,
        isGenerated: false,
        sizeClass: .renderable,
        sizeReasons: [],
        hunks: unloaded ? nil : [],
        fallback: nil,
        lane: .unstaged,
        loadState: unloaded ? .unloaded : nil
      )
    }
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-captured",
      generation: generation,
      files: files,
      summary: DiffDocumentSummary(
        filesChanged: paths.count,
        additions: paths.count,
        deletions: 0
      ),
      renderPolicy: GitWorkingTreeDiffService.defaultRenderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, copy: true),
      fileRail: try! DiffFileRailSnapshot(rows: rows)
    )
    return GitCapturedDiffSnapshot(
      repoRoot: request.repoRoot,
      requestID: request.requestID,
      source: request.source,
      classification: .complete,
      document: document
    )
  }

  func cancelAll() {
    for index in continuations.indices {
      continuations[index]?.resume(throwing: CancellationError())
      continuations[index] = nil
    }
  }

  private func status(for path: String) -> DiffFileStatus {
    path == "Two.swift" ? .added : .modified
  }
}

extension DiffPaneRuntimeHarness {
  func waitForCapturedAcquisitionCount(_ count: Int) async throws {
    try await capturedAcquisitionProbe.waitForCount(count)
  }

  func completeNextCaptured(with snapshot: GitCapturedDiffSnapshot) {
    capturedAcquisitionProbe.completeNext(with: snapshot)
  }

  func failNextCaptured(with error: GitCapturedDiffError) {
    capturedAcquisitionProbe.failNext(with: error)
  }

  func capturedSnapshot(generation: Int, paths: [String], unloaded: Bool = false) -> GitCapturedDiffSnapshot {
    capturedAcquisitionProbe.snapshot(generation: generation, paths: paths, unloaded: unloaded)
  }
}
