import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapDiffPaneTests {
  func testPollingPreservesFileAcquisitionAndDeliveryThenRevalidatesContents() async throws {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    func poll() throws {
      let demand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .diffPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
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
    session.suspendNextFileReplacement()
    harness.completeNextFile(with: harness.loadedFile(path: "One.swift"))
    await session.waitUntilFileReplacementSuspends()
    // A deferred delivery must survive a second poll too.
    try poll()
    session.resumeFileReplacement()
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
    let harness = DiffPaneRuntimeHarness()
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

  func testPollingFailureRetainsLoadedContent() async throws {
    let harness = DiffPaneRuntimeHarness()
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
    harness.completeNextFile(with: .failure(GitWorkingTreeDiffError.timeout))
    await harness.waitUntil { model.automaticRefreshTask == nil }
    XCTAssertEqual(model.lastSafeDocument?.files, retained)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertFalse(model.canRetry)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_diff_revalidation_failed")
  }

  func testPollingRecoversAfterRendererFailure() async throws {
    let harness = DiffPaneRuntimeHarness()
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
    harness.completeNext(with: GitWorkingTreeDiffSnapshot(
      repoRoot: template.repoRoot, 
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
    let harness = DiffPaneRuntimeHarness()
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

  func testScopedWatcherRefreshReadsOnlyTheNamedFileEvenForASameSizeEdit() async throws {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    try await loadTwoFiles(model, harness: harness)

    let reads = try await refresh(.paths(["One.swift"]), model, harness: harness, acquisitions: 2, reads: 1) {
      .success(harness.loadedFile(path: $0, content: "bravo"))
    }
    XCTAssertEqual(reads, ["One.swift"])
    XCTAssertEqual(content(of: "One.swift", in: model), "bravo")
    XCTAssertEqual(content(of: "Two.swift", in: model), "alpha Two.swift")
  }

  func testUnscopedWatcherRefreshReadsEveryLoadedFile() async throws {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    try await loadTwoFiles(model, harness: harness)

    let reads = try await refresh(.all, model, harness: harness, acquisitions: 2, reads: 2) {
      .success(harness.loadedFile(path: $0))
    }
    XCTAssertEqual(Set(reads), ["One.swift", "Two.swift"])
  }

  func testAFailedRevalidationMakesTheNextScopedRefreshReadEveryLoadedFile() async throws {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    try await loadTwoFiles(model, harness: harness)

    _ = try await refresh(.paths(["One.swift"]), model, harness: harness, acquisitions: 2, reads: 1) { _ in
      .failure(GitWorkingTreeDiffError.timeout)
    }
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_diff_revalidation_failed")

    let reads = try await refresh(.paths(["Two.swift"]), model, harness: harness, acquisitions: 3, reads: 2) {
      .success(harness.loadedFile(path: $0))
    }
    XCTAssertEqual(Set(reads), ["One.swift", "Two.swift"])
  }

  func testAFailedRevalidationWidensARefreshAlreadyQueuedBehindIt() async throws {
    let harness = DiffPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    try await loadTwoFiles(model, harness: harness)

    let readsBefore = harness.fileAcquisitionRequests.count
    try sendWatcherRefresh(model, harness: harness, changedPaths: .paths(["One.swift"]))
    await harness.waitForAcquisitionCount(2)
    try sendWatcherRefresh(model, harness: harness, changedPaths: .paths(["Two.swift"]))
    harness.failNext(with: GitWorkingTreeDiffError.timeout)

    await harness.waitForAcquisitionCount(3)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    // Answer reads as they come, so a refresh that skips One.swift ends instead of waiting on it.
    var answered = 0
    await harness.waitUntil("the refresh to finish") {
      if harness.fileAcquisitionContinuations.count > readsBefore + answered {
        harness.completeNextFile(
          with: harness.loadedFile(path: harness.fileAcquisitionRequests[readsBefore + answered].1.rawValue))
        answered += 1
      }
      return model.automaticRefreshTask == nil
    }
    let reads = harness.fileAcquisitionRequests.dropFirst(readsBefore).map(\.1.rawValue)
    XCTAssertEqual(Set(reads), ["One.swift", "Two.swift"])
  }

  /// Loads One.swift and Two.swift as the pane's accepted, fully read document.
  private func loadTwoFiles(_ model: DiffPaneRuntimeModel, harness: DiffPaneRuntimeHarness) async throws {
    model.setSharedVisibility(true)
    try sendWatcherRefresh(model, harness: harness)
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    await harness.waitUntil { model.presentationState == .ready }
    for (index, name) in ["One.swift", "Two.swift"].enumerated() {
      XCTAssertTrue(model.requestFileDiff(try RepositoryRelativePath(name)))
      await harness.waitForFileAcquisitionCount(index + 1)
      harness.completeNextFile(with: harness.loadedFile(path: name, content: "alpha \(name)"))
      await harness.waitUntil { model.pendingFileUpdateTasks.isEmpty && model.fileDiffTasks.isEmpty }
    }
  }

  /// Sends one watcher refresh, answers each file read it makes in turn, and returns the paths read.
  private func refresh(
    _ paths: GitChangedPaths, _ model: DiffPaneRuntimeModel, harness: DiffPaneRuntimeHarness,
    acquisitions: Int, reads expectedReads: Int, answer: (String) -> Result<DiffFile, any Error>
  ) async throws -> [String] {
    let readsBefore = harness.fileAcquisitionRequests.count
    try sendWatcherRefresh(model, harness: harness, changedPaths: paths)
    await harness.waitForAcquisitionCount(acquisitions)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    for index in 0..<expectedReads {
      await harness.waitForFileAcquisitionCount(readsBefore + index + 1)
      let path = harness.fileAcquisitionRequests[readsBefore + index].1.rawValue
      harness.completeNextFile(with: answer(path))
    }
    // An unexpected extra read would leave the refresh waiting on it.
    await harness.waitUntil { model.automaticRefreshTask == nil }
    return harness.fileAcquisitionRequests.dropFirst(readsBefore).map(\.1.rawValue)
  }

  private func content(of path: String, in model: DiffPaneRuntimeModel) -> String? {
    model.lastSafeDocument?.files.first { $0.displayPath == path }?.hunks?.first?.lines.first?.content
  }

  private func sendWatcherRefresh(
    _ model: DiffPaneRuntimeModel, harness: DiffPaneRuntimeHarness, changedPaths: GitChangedPaths = .all
  ) throws {
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .diffPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
    model.acceptSharedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(repoRoot: "/captured/repo", requestID: GitRequestID(UUID().uuidString), refreshGeneration: 1),
        snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"), model: nil, error: nil),
      receipt: receipt, slices: [.workingTree], trigger: .watcher, changedPaths: changedPaths)
  }

}
