import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testPollingPreservesFileAcquisitionAndDeliveryThenRevalidatesContents() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    func poll() throws {
      let demand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(repoRoot: "/captured/repo", requestID: GitRequestID(UUID().uuidString), refreshGeneration: 1),
          snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"), model: nil, error: nil),
        receipt: receipt, slices: [.workingTree], trigger: .watcher)
    }
    try poll()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let initialRenderCount = session.renderedDocuments.count
    let path = try RepositoryRelativePath("One.swift")
    XCTAssertTrue(model.requestFileDiff(path))
    await harness.waitForFileAcquisitionCount(1)
    try poll()
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(harness.acquisitionRequests.count, 1, "Polling must wait for active file work")
    guard harness.acquisitionRequests.count == 1 else { return }
    session.suspendNextChangesPaneUpdate()
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await session.waitUntilChangesPaneUpdateSuspends()
    // A deferred delivery must survive a second poll too.
    try poll()
    session.resumeChangesPaneUpdate()
    await harness.waitUntil { session.replacedFiles.count == 1 }
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitForFileAcquisitionCount(2)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks?.first?.lines.first?.content, "loaded")
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(session.renderedDocuments.count, initialRenderCount, "Unchanged loaded content must not restart rendering")
    XCTAssertEqual(model.lastSafeDocument?.files.first?.loadState, nil)
  }

  func testPollingChangedContentQueuesNewFileRequestDuringRenderAndRejectsOldIdentity() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }
    let first = try RepositoryRelativePath("One.swift")
    let second = try RepositoryRelativePath("Two.swift")
    XCTAssertTrue(model.requestFileDiff(first))
    await harness.waitForFileAcquisitionCount(1)
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.pendingFileUpdateTasks.isEmpty && model.fileDiffTasks.isEmpty }
    let oldIdentity = harness.identity(generation: 1)
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    await harness.waitForFileAcquisitionCount(2)
    session.suspendNextRender()
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift", content: "edited"))
    await session.waitUntilRenderSuspends()
    XCTAssertFalse(model.owns(identity: oldIdentity))
    XCTAssertTrue(model.requestFileDiff(second))
    await harness.waitForFileAcquisitionCount(3)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks?.first?.lines.first?.content, "edited")
    harness.completeNextFile(with: harness.loadedFile(path: "Two.swift"))
    await harness.waitUntil { model.pendingFileUpdateTasks.isEmpty && model.fileDiffTasks.isEmpty }
    session.resumeSuspendedRender()
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.lastSafeDocument?.files.last?.hunks?.first?.lines.first?.content, "loaded",
      "Completing the refresh must preserve foreground hydration delivered during mounting")
    XCTAssertEqual(model.requestID, model.currentDiffRequest?.requestID)
  }

  func testPollingFailureRetainsLoadedContentAndModeChangeDiscardsLateBackgroundResult() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let retained = model.lastSafeDocument?.files
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitForFileAcquisitionCount(1)
    harness.completeNextFile(with: .failure(GitChangesDiffError.timeout))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(model.lastSafeDocument?.files, retained)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertFalse(model.canRetry)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_changes_revalidation_failed")
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(3)
    model.selectMode(.staged)
    model.prepareSharedAcquisition()
    XCTAssertNil(model.automaticRefreshTask)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["Wrong.swift"]))
    for _ in 0..<100 { await Task.yield() }
    XCTAssertEqual(model.context.diffMode, .staged)
    XCTAssertTrue(model.lastSafeDocument?.files.isEmpty == true)
    XCTAssertEqual(model.presentationState, .clean)
    XCTAssertEqual(model.currentDiffRequest?.sourceMode, .staged)
    XCTAssertEqual(model.currentDiffRequest?.requestID, model.requestID)
  }

  func testPollingRecoversAfterRendererFailure() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitForFileAcquisitionCount(1)
    session.failNextRender()
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(model.presentationState, .failure)
    XCTAssertEqual(model.requestID, model.currentDiffRequest?.requestID)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(3)
    // The harness snapshot factory normally selects the first request of a generation.
    let template = harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded)
    harness.completeNext(with: GitChangesDiffSnapshot(
      repoRoot: template.repoRoot, sourceMode: template.sourceMode,
      requestID: try XCTUnwrap(model.currentDiffRequest?.requestID),
      statusIdentity: template.statusIdentity, classification: template.classification,
      document: template.document, fileActionsByID: template.fileActionsByID))
    await harness.waitForFileAcquisitionCount(2)
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertNil(model.inlineFailure)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks?.first?.lines.first?.content, "loaded")
  }

  func testPollingRedeliversUnchangedFileAfterRendererReplacementFailure() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let initialRenders = session.renderedDocuments.count
    session.failNextFileReplacement()
    XCTAssertTrue(model.requestFileDiff(try RepositoryRelativePath("One.swift")))
    await harness.waitForFileAcquisitionCount(1)
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.presentationState == .failure }
    XCTAssertTrue(session.replacedFiles.isEmpty)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    await harness.waitForFileAcquisitionCount(2)
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertEqual(session.renderedDocuments.count, initialRenders + 1)
    XCTAssertEqual(session.renderedDocuments.last?.files.first?.hunks?.first?.lines.first?.content, "loaded")
  }

  private func sendWatcherRefresh(_ model: ChangesPaneRuntimeModel, harness: ChangesPaneRuntimeHarness) throws {
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
    model.acceptSharedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(repoRoot: "/captured/repo", requestID: GitRequestID(UUID().uuidString), refreshGeneration: 1),
        snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"), model: nil, error: nil),
      receipt: receipt, slices: [.workingTree], trigger: .watcher)
  }

}
