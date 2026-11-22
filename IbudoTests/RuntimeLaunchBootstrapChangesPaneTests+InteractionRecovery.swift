import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testNativeSelectionUpdatesRailWithoutActivatingFile() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    XCTAssertTrue(model.consumeRendererIntent(.selectFile(DiffFileSelectionIntent(
      path: try RepositoryRelativePath("Two.swift"), origin: .native)), identity: harness.identity(generation: 1)))
    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.selectedPath?.rawValue, "Two.swift")
    XCTAssertTrue(harness.sessionFactory.sessions.first?.activatedFileIDs.isEmpty == true)
    await model.pendingProjectionTask?.value
    XCTAssertEqual(harness.sessionFactory.sessions.first?.changesPaneUpdates.last?.fileRail?.selectedPath?.rawValue, "Two.swift")
    XCTAssertTrue(model.selectFile(try RepositoryRelativePath("Two.swift"), origin: .tree))
    await harness.waitUntil { harness.sessionFactory.sessions.first?.activatedFileIDs.isEmpty == false }
  }

  func testFailedFileAcquisitionCanRetryWithoutRetryingBinaryFallback() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }
    let path = try RepositoryRelativePath("One.swift")
    XCTAssertTrue(model.requestFileDiff(path))
    await harness.waitForFileAcquisitionCount(1)
    let first = model.fileDiffTasks[path]
    harness.completeNextFile(with: .failure(GitChangesDiffError.timeout))
    await first?.value
    XCTAssertEqual(model.lastSafeDocument?.files.first?.fallback, .unavailable(reason: "git_changes_file_acquisition_failed"))
    XCTAssertTrue(model.requestFileDiff(path))
    XCTAssertFalse(model.requestFileDiff(path), "Concurrent retries must coalesce")
    await harness.waitForFileAcquisitionCount(2)
    let retry = model.fileDiffTasks[path]
    let file = try XCTUnwrap(model.lastSafeDocument?.files.first)
    harness.completeNextFile(with: .success(DiffFile(
      fileID: file.fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language, isBinary: true,
      isGenerated: false, sizeClass: file.sizeClass, sizeReasons: file.sizeReasons,
      hunks: nil, fallback: .metadataOnly(reason: "binary"), lane: file.lane)))
    await retry?.value
    XCTAssertFalse(model.requestFileDiff(path))
    XCTAssertEqual(harness.fileAcquisitionRequests.count, 2)
  }

  func testCancelledCheckboxMutationRemovesPendingAndRestoresAction() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true))
    await harness.waitUntil { model.presentationState == .ready }
    let action = try XCTUnwrap(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
    XCTAssertTrue(model.invokeFileAction(action))
    await harness.waitForMutationCount(1)
    let task = try XCTUnwrap(model.mutationTasks.values.first)
    harness.failMutation(error: CancellationError())
    await task.value
    XCTAssertTrue(model.pendingFileOperations.isEmpty)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.isPending, false)
    XCTAssertTrue(model.fileAction(action)?.isEligible == true)
    XCTAssertNil(model.inlineFailure)
  }
  func testFailedCheckboxCompletionCannotOverwriteModeChangedDuringSharedRefresh() async throws {
    for suspendPreparation in [true, false] {
      let harness = ChangesPaneRuntimeHarness()
      let gate = MutationRefreshGate()
      let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true,
        submitSharedRefresh: { _, _, _ in if !suspendPreparation { await gate.suspend() } })
      defer { gate.resume(); model.cancel(); harness.cancelAll() }
      model.startRefresh(operationID: nil, trigger: .automaticRestore)
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true))
      await harness.waitUntil { model.presentationState == .ready }
      model.setSharedVisibility(true)
      let probe = try XCTUnwrap(harness.sharedRefreshRuntime)
      probe.beforePreparation = {
        model.prepareSharedAcquisition(trigger: .mutation)
        if case .changesPane(let receipt) = model.sharedRefreshDemand?.source { probe.preparedRequests = [receipt] }
      }
      probe.afterPreparation = { if suspendPreparation { await gate.suspend() } }
      harness.mutationCompletion = GitOperationCompletion(refreshDomains: [.status],
        commandStartedDisposition: .failed(GitErrorClassifier.uncertainOutcome(repoRoot: "/captured/repo", family: .stage)),
        commandStartObserved: false, outcomeUncertain: true)
      XCTAssertTrue(model.invokeFileAction(try XCTUnwrap(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)))
      await harness.waitForMutationCount(1)
      let mutation = try XCTUnwrap(model.mutationTasks.values.first)
      harness.completeMutation()
      await harness.waitUntil { gate.waiting }
      model.selectMode(.staged)
      // The fake bridge does not submit status, so emulate its normal acquisition preparation.
      model.prepareSharedAcquisition()
      let newerGeneration = model.generation
      let newerRequest = model.requestID
      gate.resume()
      await mutation.value
      XCTAssertEqual(model.generation, newerGeneration)
      XCTAssertEqual(model.requestID, newerRequest)
      XCTAssertEqual(model.context.diffMode, .staged)
      XCTAssertEqual(model.presentationState, .clean)
      XCTAssertTrue(model.lastSafeDocument?.files.isEmpty == true)
      XCTAssertNil(model.inlineFailure)
      XCTAssertTrue(model.pendingFileOperations.isEmpty)
    }
  }

  @MainActor
  private final class MutationRefreshGate {
    var waiting = false
    var continuation: CheckedContinuation<Void, Never>?
    func suspend() async { waiting = true; await withCheckedContinuation { continuation = $0 } }
    func resume() { continuation?.resume(); continuation = nil }
  }

}
