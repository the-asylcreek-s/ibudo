import IbudoCore
import IbudoServices
import IbudoPaneRuntime
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testManualRefreshKeepsLoadedDiffUntilReplacementIsAcquired() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"])
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    model.refresh()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let metadata = harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded)
    let replacement = harness.snapshot(generation: 1, paths: ["One.swift"]).document.files[0]
    harness.completeNext(with: metadata)
    try await awaitManualRefresh { !harness.fileAcquisitionRequests.isEmpty }
    XCTAssertEqual(model.lastSafeDocument?.files, initial.document.files,
      "Metadata must not replace readable content with unloaded placeholders")
    XCTAssertEqual(harness.fileAcquisitionRequests.count, 1)
    guard harness.fileAcquisitionRequests.count == 1 else { return }
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    let store = WorkspaceTabStore()
    model.commentOwner = { ChangesPaneCommentOwner(store: store, tabID: store.selectedTabID) }
    let file = initial.document.files[0]
    let line = try XCTUnwrap(file.hunks?.first?.lines.first)
    let anchor = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: file.fileID, lineID: line.lineID, side: .new, offset: 0),
      end: DiffLineAnchor(fileID: file.fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    let commentDocument = DiffDocument(documentID: initial.document.documentID, sourceKey: initial.document.sourceKey,
      generation: initial.document.generation, files: initial.document.files, summary: initial.document.summary,
      renderPolicy: initial.document.renderPolicy, capabilities: DiffRendererCapabilities(commentChip: true))
    let selection = try XCTUnwrap(ComposerDiffSelection.resolve(anchor, in: commentDocument, repoRoot: "/captured/repo"))
    let comment = try ComposerSourceComment(id: ComposerSourceCommentID("manual-refresh-context"),
      location: selection.location, lineRange: selection.lineRange, selectedText: selection.selectedText,
      commentText: "Keep context", diffSide: .new,
      diffProvenance: ComposerDiffProvenance(sourceKey: initial.document.sourceKey, anchor: anchor,
        selectedTextDigest: selection.selectedTextDigest, lane: file.lane,
        changesContext: model.context.replacingSelectedFile("One.swift"), contextLines: 23))
    _ = store.addComposerSourceComment(comment, for: store.selectedTabID)
    harness.completeNextFile(with: .success(replacement))
    try await awaitManualRefresh { harness.fileAcquisitionRequests.count == 2 }
    XCTAssertEqual(harness.fileAcquisitionRequests.last?.0.contextLines, 23)
    XCTAssertEqual(model.lastSafeDocument?.files, initial.document.files)
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    harness.completeNextFile(with: .success(replacement))
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks, replacement.hunks)
    XCTAssertNil(model.lastSafeDocument?.files.first?.loadState)
  }

  func testSupersededManualHydrationCannotPublishOldReplacement() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"])
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    model.refresh()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    try await awaitManualRefresh { !harness.fileAcquisitionRequests.isEmpty }
    XCTAssertEqual(harness.fileAcquisitionRequests.count, 1)
    guard harness.fileAcquisitionRequests.count == 1 else { return }
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    let obsolete = harness.snapshot(generation: 1, paths: ["One.swift"]).document.files[0]
    model.refresh()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNextFile(with: .success(obsolete))
    let newest = harness.snapshot(generation: 1, paths: ["Two.swift"])
    harness.completeNext(with: newest)
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.lastSafeDocument?.files, newest.document.files)
    XCTAssertEqual(model.lastSafeDocument?.generation, 1)
  }

  func testFailedManualHydrationKeepsOldContentAndDoesNotLoadNewFiles() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"])
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    model.refresh()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"], loadState: .unloaded))
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    XCTAssertEqual(harness.fileAcquisitionRequests.map { $0.1.rawValue }, ["One.swift"])
    harness.completeNextFile(with: .failure(GitChangesDiffError.commandFailed))
    try await awaitManualRefresh { model.inlineFailure != nil }
    XCTAssertEqual(model.lastSafeDocument?.files, initial.document.files)
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertNotNil(model.inlineFailure)
    XCTAssertEqual(harness.fileAcquisitionRequests.count, 1)
  }

  func testAcceptedActionsRemainCallableWhileManualStatusAndDiffAreDelayed() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let status = ManualStatusProbe()
    let model = harness.makeModel(repoRoot: "/captured/repo", statusRefresh: { _, _ in try await status.read() })
    defer { model.cancel(); harness.cancelAll(); status.finish() }
    model.load()
    try await awaitManualRefresh { status.pending != nil }
    status.finish(with: harness.statusSnapshot(repoRoot: "/captured/repo"))
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    let identity = harness.identity(generation: 1)
    var previews = 0
    let support = try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in previews += 1; return nil })
    model.refresh()
    try await awaitManualRefresh { status.pending != nil }
    XCTAssertEqual(model.presentationState, .ready)
    XCTAssertTrue(model.canRefresh)
    XCTAssertNotNil(model.nativeSupport(identity: identity) { _, _, _ in nil })
    XCTAssertNil(support.provider.performFileAction(support.context, "One.swift", .openPreview))
    status.finish(with: harness.statusSnapshot(repoRoot: "/captured/repo"))
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    XCTAssertEqual(model.generation, 1)
    XCTAssertNil(support.provider.performFileAction(support.context, "One.swift", .openPreview))
    XCTAssertEqual(previews, 2)
    XCTAssertEqual(model.fileAction(try XCTUnwrap(initial.document.fileRail?.rows.first?.stageActionID))?.isEligible, true)
    harness.completeNext(with: initial)
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.presentationState, .ready)
  }

  func testOpaqueMutationCancelsDelayedRevalidationBeforeItCanPublish() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    model.refresh()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    harness.completeNext(with: harness.snapshot(generation: 1, paths: ["One.swift"], loadState: .unloaded))
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    let obsoleteTask = model.automaticRefreshTask
    XCTAssertTrue(model.invokeFileAction(try XCTUnwrap(initial.document.fileRail?.rows.first?.stageActionID)))
    harness.completeNextFile(with: .success(initial.document.files[0]))
    await obsoleteTask?.value
    XCTAssertEqual(model.presentationState, .pending)
    XCTAssertFalse(model.pendingFileOperations.isEmpty)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks, initial.document.files.first?.hunks)
    XCTAssertTrue(model.lastSafeDocument?.fileRail?.rows.first?.isPending == true)
    // Let the harness register its command continuation before deferred cancellation drains it.
    await harness.waitForMutationCount(1)
  }

  func testSharedRefreshAndVisibilityPreserveAcceptedActionIdentity() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
    defer { model.cancel(); harness.cancelAll() }
    model.setSharedVisibility(true)
    try deliverManualStatus(model, harness: harness, trigger: .context)
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    let identity = harness.identity(generation: 1)
    model.prepareSharedAcquisition(trigger: .manual)
    XCTAssertNotNil(model.nativeSupport(identity: identity) { _, _, _ in nil })
    model.setSharedVisibility(false)
    model.setSharedVisibility(true)
    XCTAssertEqual(model.generation, 1)
    XCTAssertEqual(model.presentationState, .ready)
    let support = try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in nil })
    try deliverManualStatus(model, harness: harness, trigger: .manual)
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    XCTAssertNil(support.provider.performFileAction(support.context, "One.swift", .openPreview))
    XCTAssertEqual(model.fileAction(try XCTUnwrap(initial.document.fileRail?.rows.first?.stageActionID))?.isEligible, true)
    harness.completeNext(with: initial)
    await model.automaticRefreshTask?.value
    XCTAssertEqual(model.generation, 1)
  }

  func testWiderContextReadKeepsLoadedTextDuringSuccessAndFailure() async throws {
    for fails in [false, true] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/captured/repo")
      defer { model.cancel(); harness.cancelAll() }
      model.load()
      try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
      let initial = harness.snapshot(generation: 1, paths: ["One.swift"])
      harness.completeNext(with: initial)
      try await awaitManualRefresh { model.presentationState == .ready }
      let path = try RepositoryRelativePath("One.swift")
      XCTAssertTrue(model.requestFileDiff(path, revealContext: true))
      try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
      XCTAssertEqual(model.lastSafeDocument?.files, initial.document.files)
      harness.completeNextFile(with: fails ? .failure(GitChangesDiffError.commandFailed) : .success(harness.loadedFile(path: "One.swift")))
      try await awaitManualRefresh { model.fileDiffTasks[path] == nil }
      XCTAssertNil(model.lastSafeDocument?.files.first?.loadState)
      XCTAssertEqual(model.lastSafeDocument?.files.first?.hunks?.first?.lines.first?.content, fails ? "line 0" : "loaded")
    }
  }

  func testCancelledInitialReadCanRetryAfterMutationFailure() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    try await awaitManualRefresh { harness.acquisitionContinuations.contains { $0 != nil } }
    let initial = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true, loadState: .unloaded)
    harness.completeNext(with: initial)
    try await awaitManualRefresh { model.presentationState == .ready }
    let path = try RepositoryRelativePath("One.swift")
    XCTAssertTrue(model.requestFileDiff(path))
    try await awaitManualRefresh { harness.fileAcquisitionContinuations.contains { $0 != nil } }
    XCTAssertTrue(model.invokeFileAction(try XCTUnwrap(initial.document.fileRail?.rows.first?.stageActionID)))
    await harness.waitForMutationCount(1)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.loadState, .unloaded)
    harness.failMutation()
    try await awaitManualRefresh { model.pendingFileOperations.isEmpty }
    XCTAssertTrue(model.requestFileDiff(path))
    let newTask = model.fileDiffTasks[path]
    harness.completeNextFile(with: .success(harness.loadedFile(path: "One.swift")))
    try await awaitManualRefresh { harness.fileAcquisitionRequests.count == 2 && harness.fileAcquisitionContinuations.contains { $0 != nil } }
    XCTAssertNotNil(model.fileDiffTasks[path], "Old cancellation must not remove the retry's task")
    harness.completeNextFile(with: .success(harness.loadedFile(path: "One.swift")))
    await newTask?.value
    XCTAssertNil(model.lastSafeDocument?.files.first?.loadState)
  }

  private func deliverManualStatus(_ model: ChangesPaneRuntimeModel, harness: ChangesPaneRuntimeHarness,
    trigger: GitRepositoryRefreshTrigger) throws {
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let receipt) = demand.source else { return XCTFail("Missing receipt") }
    model.acceptSharedRefresh(GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(repoRoot: "/captured/repo", requestID: GitRequestID("status"), refreshGeneration: model.generation),
      snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"), model: nil, error: nil),
      receipt: receipt, slices: [.workingTree], trigger: trigger)
  }

  private func awaitManualRefresh(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    guard condition() else { throw NSError(domain: "ManualRevalidationTimeout", code: 1) }
  }
}

@MainActor
private final class ManualStatusProbe {
  var pending: CheckedContinuation<GitRepositorySnapshot, Error>?
  func read() async throws -> GitRepositorySnapshot {
    try await withCheckedThrowingContinuation { pending = $0 }
  }
  func finish(with snapshot: GitRepositorySnapshot? = nil) {
    if let snapshot { pending?.resume(returning: snapshot) }
    else { pending?.resume(throwing: CancellationError()) }
    pending = nil
  }
}
