import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class NativeDiffPaneSupportTests: XCTestCase {
  func testExpandedContextKeepsPaneIdentityAndHunkStagingUsesCapturedRepository() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let identity = try fixture.identity()
    let support = try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in nil })
    let file = try XCTUnwrap(model.lastSafeDocument?.files.first)
    let load = try XCTUnwrap(support.provider.contextFile)
    let expanded = try await load(support.context, RepositoryRelativePath("Value.txt"), .unstaged, 20)
    XCTAssertEqual(expanded.fileID, file.fileID)
    XCTAssertGreaterThan(expanded.hunks?.flatMap(\.lines).count ?? 0, file.hunks?.flatMap(\.lines).count ?? 0)
    XCTAssertNoThrow(try DiffContextExpansion(file: file).validate(expanded))
    let hunk = try XCTUnwrap(file.hunks?.first)
    XCTAssertNil(support.provider.applyHunk?(support.context, file, hunk, nil))
    XCTAssertNotNil(support.stageOrUnstageAll(), "Another mutation must be refused synchronously")
    XCTAssertFalse(model.invokeSelectedFileAction(.stage))
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready }
    XCTAssertNil(model.inlineFailure)
    let staged = try fixture.git(["diff", "--cached", "--", "Value.txt"])
    XCTAssertTrue(staged.contains("changed ten"))
    XCTAssertFalse(staged.contains("changed thirty"))
    XCTAssertTrue(try fixture.git(["diff", "--", "Value.txt"]).contains("changed thirty"))
    let remainingAction = try XCTUnwrap(model.currentSnapshot?.fileActionsByID.values.first { $0.operation == .stage })
    XCTAssertTrue(remainingAction.isEligible)
    XCTAssertNotNil(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
  }

  func testCapturedImagesComeFromTheStashAndFromTheWorkingTree() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let image = fixture.root.appendingPathComponent("image.png")
    let stashed = Data([0x89, 0x50, 0x4E, 0x47, 0, 1])
    let onDisk = Data([0x89, 0x50, 0x4E, 0x47, 0, 2])
    try stashed.write(to: image)
    _ = try fixture.git(["stash", "push", "--include-untracked"])
    _ = try fixture.git(["branch", "base"])
    try onDisk.write(to: image)
    let stash = try GitObjectID(
      fixture.git(["rev-parse", "stash@{0}"]).trimmingCharacters(in: .whitespacesAndNewlines))

    let sources: [(CapturedDiffSource, Data)] = [
      (.stash(ref: "stash@{0}", objectID: stash), stashed),
      (.branch(GitBranchScopeRefs(base: nil, against: "refs/heads/base")), onDisk),
    ]
    for (source, expected) in sources {
      let model = fixture.capturedModel(source)
      defer { model.cancel() }
      model.load()
      try await fixture.wait { model.presentationState == .ready }
      let identity = try XCTUnwrap(model.presentedCapturedProjectionIdentity)
      let support = try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in nil })
      let file = try XCTUnwrap(model.lastSafeDocument?.files.first { $0.displayPath == "image.png" })
      guard case .loaded(let data, _) = try await XCTUnwrap(support.provider.images).read(support.context, file, nil)
      else { return XCTFail("No image for \(source)") }
      XCTAssertEqual(data, expected)
    }
  }

  func testAutomaticRefreshChecksImagesAgain() async throws {
    let fixture = try await Fixture(useNativeSession: true)
    defer { fixture.close() }
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    // The same size, so status and the diff look the same after the edit.
    let before = Data([0x89, 0x50, 0x4E, 0x47, 0, 1])
    let after = Data([0x89, 0x50, 0x4E, 0x47, 0, 2])
    let tracked = fixture.root.appendingPathComponent("tracked.png")
    let untracked = fixture.root.appendingPathComponent("untracked.png")
    try Data([0x89, 0x50, 0x4E, 0x47, 0, 0]).write(to: tracked)
    _ = try fixture.git(["add", "tracked.png"])
    _ = try fixture.git(["commit", "-qm", "image"])
    try before.write(to: tracked)
    try before.write(to: untracked)
    try await fixture.automaticRefresh()
    try await fixture.finishNativeDelivery()

    // Syntax colours follow the context's changes, and a poll must not re-read every text file.
    XCTAssertNil(session.state.support?.context.contentChanges)
    func versions() throws -> [Int] {
      let images = try XCTUnwrap(session.state.support?.provider.images)
      return try [tracked, untracked].map {
        try XCTUnwrap(images.contentChanges).lastChange(of: $0.lastPathComponent)
      }
    }
    for (index, url) in [tracked, untracked].enumerated() {
      let old = try versions()
      try after.write(to: url)
      try await fixture.automaticRefresh(changedPaths: .paths([url.lastPathComponent]))
      try await fixture.finishNativeDelivery()
      let new = try versions()
      XCTAssertGreaterThan(new[index], old[index], url.lastPathComponent)
      XCTAssertEqual(new[1 - index], old[1 - index], "The other image did not change")
    }
  }

  func testBulkActionsFollowTheWorkingTreeAndStageEverything() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let model = fixture.model
    XCTAssertTrue(model.isActionAvailable(.stageAll))
    XCTAssertTrue(model.isActionAvailable(.revertAll))
    XCTAssertFalse(model.isActionAvailable(.unstageAll), "Nothing is staged yet")

    XCTAssertNil(model.startNativeStageAll(true))
    XCTAssertFalse(model.isActionAvailable(.stageAll), "A bulk mutation is already running")
    try await fixture.wait {
      model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready
        && !model.isActionAvailable(.stageAll)
    }
    XCTAssertEqual(try fixture.git(["diff", "--", "Value.txt"]), "")
    XCTAssertFalse(model.isActionAvailable(.revertAll), "Nothing is left unstaged")
    XCTAssertTrue(model.isActionAvailable(.unstageAll))
  }

  func testChangedHunkFailureLeavesIndexUntouchedAndPublishesFailure() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let identity = try fixture.identity()
    let file = try XCTUnwrap(model.lastSafeDocument?.files.first)
    let hunk = try XCTUnwrap(file.hunks?.first)
    let path = fixture.root.appendingPathComponent("Value.txt")
    let changed = try String(contentsOf: path, encoding: .utf8).replacingOccurrences(of: "changed ten", with: "changed again")
    try changed.write(to: path, atomically: true, encoding: .utf8)
    XCTAssertNil(model.startNativeMutation(.hunk(file, hunk), identity: identity))
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil }
    XCTAssertNotNil(model.inlineFailure)
    XCTAssertTrue(model.pendingFileOperations.isEmpty)
    XCTAssertEqual(try fixture.git(["diff", "--cached", "--numstat"]), "")
  }

  func testRevertConfirmationFromPreviousRefreshCannotUseCurrentProvider() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let oldIdentity = try fixture.identity()
    let oldSupport = try XCTUnwrap(model.nativeSupport(identity: oldIdentity) { _, _, _ in nil })
    let selected = try XCTUnwrap(oldSupport.context.snapshot?.workingTree.changedFiles)
    let path = fixture.root.appendingPathComponent("Value.txt")
    let changed = try String(contentsOf: path, encoding: .utf8).replacingOccurrences(of: "changed ten", with: "new work after confirmation")
    try changed.write(to: path, atomically: true, encoding: .utf8)
    model.refresh()
    try await fixture.wait { model.presentedRequestID?.rawValue != oldIdentity.requestID && model.presentationState == .ready }
    let currentSupport = try XCTUnwrap(model.nativeSupport(identity: fixture.identity()) { _, _, _ in nil })
    XCTAssertEqual(currentSupport.context.snapshot?.workingTree.changedFiles, selected,
      "Status equality alone cannot distinguish the newly edited content")
    let revert = try XCTUnwrap(currentSupport.provider.revert)
    XCTAssertNotNil(revert(oldSupport.context, selected))
    XCTAssertNil(model.nativeMutationOperationID)
    XCTAssertTrue(model.pendingFileOperations.isEmpty)
    XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), changed)
    XCTAssertEqual(try fixture.git(["diff", "--cached", "--numstat"]), "")
  }

  func testSupersededExecutionCannotStartNativeMutation() async throws {
    let gate = ExecutionGate()
    let fixture = try await Fixture(gate: gate)
    defer { fixture.close() }
    let model = fixture.model
    let identity = try fixture.identity()
    XCTAssertNil(model.startNativeMutation(.all(.unstaged), identity: identity))
    try await fixture.wait { gate.waiting }
    gate.returnUnavailable = true
    gate.resume()
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil }
    XCTAssertEqual(try fixture.git(["diff", "--cached", "--numstat"]), "")
    XCTAssertTrue(model.pendingFileOperations.isEmpty)
  }

  func testRestoredLocalPaneBindsNativeServicesBeforeSidebarDiscovery() async throws {
    let fixture = try await Fixture(useNativeSession: true, useProductionBinding: true)
    defer { fixture.close() }
    let model = fixture.model
    XCTAssertNotNil(model.dependencies.resolveNativeExecution,
      "A restored local pane must bind native services without a focused sidebar bundle")
    let resolver = try XCTUnwrap(model.dependencies.resolveNativeExecution)
    let resolved = await resolver()
    XCTAssertEqual(resolved?.repositoryID, fixture.bundle.repositoryID)
    try await fixture.finishNativeDelivery()
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    XCTAssertFalse(session.state.statisticsFailed)
    XCTAssertNotNil(session.state.fileStatistics["Value.txt"])
    XCTAssertEqual(session.state.support?.canMutate, true)
    let support = try XCTUnwrap(session.state.support)
    XCTAssertNil(support.stageOrUnstageAll())
    // Uncommitted keeps the fully staged file listed under its staged lane.
    try await fixture.wait {
      model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready
        && model.lastSafeDocument?.files.map(\.lane) == [.staged]
    }
    XCTAssertNil(model.inlineFailure)
    XCTAssertTrue(try fixture.git(["diff", "--cached", "--", "Value.txt"]).contains("changed ten"))
    XCTAssertEqual(try fixture.git(["diff", "--", "Value.txt"]), "")
  }

  func testAutomaticRefreshReplacesUntrackedStatisticsWithoutRetainingWarning() async throws {
    let fixture = try await Fixture(useNativeSession: true, initialUntracked: true)
    defer { fixture.close() }
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    try await fixture.finishNativeDelivery()
    XCTAssertFalse(session.state.statisticsFailed)
    XCTAssertNotNil(session.state.fileStatistics["Old.txt"])
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Old.txt"))
    try "replacement\n".write(to: fixture.root.appendingPathComponent("New.txt"), atomically: true, encoding: .utf8)
    try await fixture.automaticRefresh()
    try await fixture.finishNativeDelivery()
    XCTAssertTrue(session.state.document?.files.contains(where: { $0.displayPath == "New.txt" }) == true)
    XCTAssertFalse(session.state.statisticsFailed, "Successful automatic refresh must clear stale statistics failures")
    XCTAssertNotNil(session.state.fileStatistics["New.txt"])
    XCTAssertNil(session.state.fileStatistics["Old.txt"])
    XCTAssertEqual(session.state.support?.context.snapshot?.workingTree, fixture.model.statusSnapshot?.workingTree)
    XCTAssertEqual(session.state.support?.canMutate, true)
    let row = try XCTUnwrap(session.state.rows.first(where: { $0.path == "New.txt" }))
    XCTAssertNotNil(session.state.checkboxAction(for: row))
  }

  func testAutomaticSameMetadataEditKeepsNativeMutationControlsEnabled() async throws {
    let fixture = try await Fixture(useNativeSession: true)
    defer { fixture.close() }
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    try await fixture.finishNativeDelivery()
    XCTAssertEqual(session.state.support?.canMutate, true)
    let previousIdentity = session.state.identity
    let previousStatus = fixture.model.statusSnapshot?.workingTree
    let previousSummary = fixture.model.lastSafeDocument?.summary
    let path = fixture.root.appendingPathComponent("Value.txt")
    let changed = try String(contentsOf: path, encoding: .utf8).replacingOccurrences(of: "changed ten", with: "updated ten")
    try changed.write(to: path, atomically: true, encoding: .utf8)
    try await fixture.automaticRefresh()
    try await fixture.finishNativeDelivery()
    XCTAssertEqual(fixture.model.statusSnapshot?.workingTree, previousStatus)
    XCTAssertEqual(fixture.model.lastSafeDocument?.summary, previousSummary)
    XCTAssertNotEqual(session.state.identity, previousIdentity)
    XCTAssertTrue(session.state.document?.files.flatMap { $0.hunks?.flatMap(\.lines) ?? [] }
      .contains(where: { $0.content == "updated ten" }) == true)
    XCTAssertFalse(fixture.model.isApplyingAutomaticRefresh)
    XCTAssertEqual(fixture.model.presentationState, .ready)
    XCTAssertFalse(session.state.statisticsFailed)
    XCTAssertEqual(session.state.support?.canMutate, true, "The accepted refresh must publish enabled native controls")
    let row = try XCTUnwrap(session.state.rows.first(where: { $0.path == "Value.txt" }))
    XCTAssertNotNil(session.state.checkboxAction(for: row))
  }

  func testNativeActionsRemainUsableDuringRefreshAndRejectLatePreMutationDiff() async throws {
    for stageAll in [false, true] {
      let gate = RevalidationGate()
      let fixture = try await Fixture(useNativeSession: true, revalidationGate: gate)
      defer { gate.resume(); fixture.close() }
      try await fixture.finishNativeDelivery()
      let model = fixture.model
      let session = try XCTUnwrap(fixture.nativeHarness?.session)
      let acceptedIdentity = try XCTUnwrap(session.state.identity)
      let acceptedDocument = try XCTUnwrap(session.state.document)
      gate.armed = true
      model.refresh()
      try await fixture.wait { gate.waiting }
      let oldRead = try XCTUnwrap(model.automaticRefreshTask)
      XCTAssertEqual(session.state.identity, acceptedIdentity)
      XCTAssertEqual(session.state.document, acceptedDocument)
      XCTAssertEqual(model.presentationState, .ready)
      XCTAssertTrue(model.canRefresh)
      XCTAssertTrue(session.state.canRead)
      let support = try XCTUnwrap(session.state.support)
      XCTAssertTrue(support.canMutate)
      let file = try XCTUnwrap(model.lastSafeDocument?.files.first)
      let row = try XCTUnwrap(session.state.rows.first)
      XCTAssertNotNil(session.state.checkboxAction(for: row))
      let expandContext = try XCTUnwrap(support.provider.contextFile)
      let expanded = try await expandContext(support.context, RepositoryRelativePath("Value.txt"), .unstaged, 20)
      XCTAssertGreaterThan(expanded.hunks?.flatMap(\.lines).count ?? 0, file.hunks?.flatMap(\.lines).count ?? 0)
      if stageAll {
        XCTAssertNil(support.stageOrUnstageAll())
      } else {
        let apply = try XCTUnwrap(support.provider.applyHunk)
        XCTAssertNil(apply(support.context, file, try XCTUnwrap(file.hunks?.first), nil))
      }
      try await fixture.wait {
        model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.pendingFileOperations.isEmpty
          && model.presentationState == .ready
          && model.lastSafeDocument?.files.map(\.lane) == (stageAll ? [.staged] : [.staged, .unstaged])
      }
      let afterMutation = model.lastSafeDocument
      gate.resume()
      await oldRead.value
      XCTAssertEqual(model.lastSafeDocument, afterMutation, "The old read cannot undo the mutation refresh")
      XCTAssertNil(model.inlineFailure)
      let index = try fixture.git(["diff", "--cached", "--", "Value.txt"])
      XCTAssertTrue(index.contains("changed ten"))
      XCTAssertEqual(index.contains("changed thirty"), stageAll)
    }
  }

  func testNativeMutationKeepsItsPathsPendingUntilSharedRefreshReturns() async throws {
    let gate = ExecutionGate()
    let fixture = try await Fixture(submitGate: gate)
    defer { gate.resume(); fixture.close() }
    let model = fixture.model
    XCTAssertNil(try model.startNativeMutation(.all(.unstaged), identity: fixture.identity()))
    try await fixture.wait { gate.waiting }
    // The shared refresh retains this path as pending until its submission finishes.
    model.accept(snapshot: try XCTUnwrap(model.baseSnapshot), status: try XCTUnwrap(model.statusSnapshot))
    let identity = try fixture.identity()
    XCTAssertEqual(model.presentationState, .pending)
    XCTAssertNotNil(model.nativeMutationOperationID)
    XCTAssertTrue(try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in nil }).canMutate)
    XCTAssertNotNil(model.startNativeMutation(.all(.unstaged), identity: identity))
    gate.resume()
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil }
    await model.pendingProjectionTask?.value
    XCTAssertTrue(try XCTUnwrap(model.nativeSupport(identity: identity) { _, _, _ in nil }).canMutate)
  }

  @MainActor
  private final class RevalidationGate {
    var armed = false
    var waiting = false
    var failAcquisition = false
    func consumeFailure() -> Bool { defer { failAcquisition = false }; return failAcquisition }
    private var continuation: CheckedContinuation<Void, Never>?
    func suspendIfArmed() async {
      guard armed else { return }
      armed = false
      waiting = true
      await withCheckedContinuation { continuation = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil; waiting = false }
  }

  func testCapturedNativeConflictUsesSharedUndoHistoryAndStagesResolution() async throws {
    let fixture = try await Fixture(initialConflict: true)
    defer { fixture.close() }
    let store = GitFocusedRepoRuntimeStore(repositoryRefreshService: fixture.bundle.refresh,
      repositoryMutationService: fixture.bundle.mutation, traceRecorder: nil)
    let model = fixture.model
    func support() throws -> NativeDiffPaneSupport {
      try XCTUnwrap(model.nativeSupport(identity: fixture.identity(), conflictStore: store) { _, _, _ in nil })
    }
    var current = try support()
    let original = try await XCTUnwrap(current.provider.conflictFile)(current.context, "Value.txt")
    XCTAssertEqual(original.snapshot.document.regions.count, 1)
    let resolved = try await XCTUnwrap(current.provider.conflictAction)(current.context, original.snapshot,
      .accept(regionID: original.snapshot.document.regions[0].id, choice: .incoming))
    XCTAssertEqual(resolved?.canUndo, true)
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready }
    current = try support()
    let shared = try await store.loadConflict(current.context, path: "Value.txt", bundle: fixture.bundle, validate: {})
    XCTAssertTrue(shared.canUndo, "Native and sidebar must use the same repository/path history")
    XCTAssertTrue(shared.snapshot.document.regions.isEmpty)
    let undone = try await XCTUnwrap(current.provider.conflictAction)(current.context, shared.snapshot, .undo)
    XCTAssertEqual(undone?.snapshot.document.data, original.snapshot.document.data)
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready }
    current = try support()
    let loaded = try await XCTUnwrap(current.provider.conflictFile)(current.context, "Value.txt")
    _ = try await XCTUnwrap(current.provider.conflictAction)(current.context, loaded.snapshot,
      .accept(regionID: loaded.snapshot.document.regions[0].id, choice: .current))
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .ready }
    current = try support()
    let final = try await XCTUnwrap(current.provider.conflictFile)(current.context, "Value.txt")
    XCTAssertTrue(final.canStage)
    _ = try await XCTUnwrap(current.provider.conflictAction)(current.context, final.snapshot, .stage)
    try await fixture.wait { model.mutationTasks.isEmpty && model.nativeMutationOperationID == nil && model.presentationState == .clean }
    XCTAssertEqual(try fixture.git(["ls-files", "-u"]), "")
    XCTAssertTrue(store.conflictSession.history.isEmpty)
  }

  func testTwoQueuedNativeConflictChoicesWaitForRealRefreshAndReadyAuthority() async throws {
    let fixture = try await Fixture(useNativeSession: true, initialConflict: true, twoConflictRegions: true)
    defer { fixture.close() }
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    await fixture.model.pendingProjectionTask?.value
    await session.state.prepareConflicts()
    let initial = try XCTUnwrap(session.state.conflictPreview.conflicts["Value.txt"])
    XCTAssertEqual(initial.snapshot.document.regions.count, 2)
    let initialRequest = fixture.model.requestID
    session.state.performConflict(.accept(regionID: initial.snapshot.document.regions[0].id, choice: .incoming), path: "Value.txt")
    session.state.performConflict(.accept(regionID: initial.snapshot.document.regions[1].id, choice: .current), path: "Value.txt")
    try await fixture.wait { session.state.conflictPreview.conflictBusy.isEmpty }
    XCTAssertNil(session.state.conflictPreview.conflictActionFailures["Value.txt"])
    XCTAssertNotEqual(fixture.model.requestID, initialRequest)
    XCTAssertNil(fixture.model.nativeMutationOperationID)
    XCTAssertEqual(session.state.support?.canMutate, true)
    let text = try String(contentsOf: fixture.root.appendingPathComponent("Value.txt"), encoding: .utf8)
    XCTAssertTrue(text.contains("incoming ten"))
    XCTAssertTrue(text.contains("current thirty"))
    XCTAssertFalse(text.contains("<<<<<<<"))
    let final = try XCTUnwrap(session.state.conflictPreview.conflicts["Value.txt"])
    XCTAssertTrue(final.canUndo)
    XCTAssertTrue(final.canStage)
  }

  func testConflictQueuesBehindIndependentFileStage() async throws {
    try await verifyIndependentFileStage(stageFirst: true)
  }

  func testTwoConflictChoicesAndIndependentStageShareRefreshBoundary() async throws {
    try await verifyIndependentFileStage(twoRegions: true)
  }

  func testRefreshDuringConflictAndQueuedStageWaitsForWrites() async throws {
    try await verifyIndependentFileStage(twoRegions: true, requestRefresh: true)
  }

  func testSharedRefreshQueuedBeforeFileStageAcceptsStatusAndPublishesBeforeWrite() async throws {
    try await verifyIndependentFileStage(requestRefresh: true, sharedRefreshFirst: true)
  }

  private func verifyIndependentFileStage(stageFirst: Bool = false,
    twoRegions: Bool = false, requestRefresh: Bool = false, sharedRefreshFirst: Bool = false) async throws {
    let gate = RevalidationGate()
    let manualGate = RevalidationGate()
    let acquisitionGate = RevalidationGate()
    let fixture = try await Fixture(useNativeSession: true, initialUntracked: true,
      revalidationGate: acquisitionGate, initialConflict: true, twoConflictRegions: twoRegions,
      conflictWriteGate: gate, manualRefreshGate: manualGate, useSharedManualRefresh: sharedRefreshFirst)
    defer { gate.resume(); manualGate.resume(); acquisitionGate.resume(); fixture.close() }
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    await fixture.model.pendingProjectionTask?.value
    await session.state.prepareConflicts()
    let conflict = try XCTUnwrap(session.state.conflictPreview.conflicts["Value.txt"])
    gate.armed = true
    if stageFirst {
      let row = try XCTUnwrap(session.state.rows.first { $0.path == "Old.txt" })
      try XCTUnwrap(session.state.checkboxAction(for: row))()
      try await fixture.wait { gate.waiting }
      await fixture.model.pendingProjectionTask?.value
    }
    session.state.performConflict(.accept(regionID: conflict.snapshot.document.regions[0].id,
      choice: .incoming), path: "Value.txt")
    if !stageFirst {
      try await fixture.wait { gate.waiting }
      await fixture.model.pendingProjectionTask?.value
      XCTAssertEqual(session.state.support?.canMutate, true)
      if sharedRefreshFirst {
        manualGate.armed = true
        fixture.model.refresh()
      }
      let row = try XCTUnwrap(session.state.rows.first { $0.path == "Old.txt" })
      try XCTUnwrap(session.state.checkboxAction(for: row))()
    }
    let oldPath = try RepositoryRelativePath("Old.txt")
    try await fixture.wait {
      fixture.model.pendingFileOperations.values.contains { $0.paths.contains(oldPath) }
    }
    if twoRegions {
      session.state.performConflict(.accept(regionID: conflict.snapshot.document.regions[1].id,
        choice: .current), path: "Value.txt")
    }
    XCTAssertFalse(try fixture.git(["diff", "--cached", "--name-only"]).contains("Old.txt"))
    if requestRefresh {
      manualGate.armed = true
      XCTAssertTrue(fixture.model.canRefresh)
      let requestID = fixture.model.requestID
      fixture.model.refresh()
      fixture.model.refresh()
      XCTAssertNotNil(fixture.model.queuedManualRefreshTask)
      XCTAssertEqual(fixture.model.requestID, requestID)
    }
    gate.resume()
    if requestRefresh {
      try await fixture.wait { manualGate.waiting }
      let waitingBytes = try String(contentsOf: fixture.root.appendingPathComponent("Value.txt"), encoding: .utf8)
      if twoRegions { XCTAssertTrue(waitingBytes.contains("<<<<<<<"), "The second queued choice must wait for Refresh") }
      if sharedRefreshFirst { XCTAssertFalse(try fixture.git(["diff", "--cached", "--name-only"]).contains("Old.txt")) }
      acquisitionGate.armed = true
      manualGate.resume()
      try await fixture.wait { acquisitionGate.waiting }
      let acquiringBytes = try String(contentsOf: fixture.root.appendingPathComponent("Value.txt"), encoding: .utf8)
      if twoRegions { XCTAssertTrue(acquiringBytes.contains("<<<<<<<"), "Status completion must not release queued writes before acquisition") }
      if sharedRefreshFirst { XCTAssertFalse(try fixture.git(["diff", "--cached", "--name-only"]).contains("Old.txt")) }
      acquisitionGate.resume()
    }
    try await fixture.wait {
      fixture.model.mutationTasks.isEmpty && fixture.model.nativeConflictTask == nil
        && fixture.model.pendingFileOperations.isEmpty && session.state.conflictPreview.conflictBusy.isEmpty
        && fixture.model.queuedManualRefreshTask == nil
    }
    await fixture.model.refreshTask?.value
    XCTAssertNil(fixture.model.inlineFailure)
    XCTAssertNil(session.state.conflictPreview.conflictActionFailures["Value.txt"])
    XCTAssertEqual(try fixture.git(["show", ":Old.txt"]), "original\n")
    let resolved = try String(contentsOf: fixture.root.appendingPathComponent("Value.txt"), encoding: .utf8)
    XCTAssertTrue(resolved.contains("incoming ten"))
    XCTAssertFalse(resolved.contains("<<<<<<<"))
  }

  func testSiblingCheckboxRemainsAvailableThroughoutMutationRefreshDelivery() async throws {
    for operation in ["file", "conflict", "hunk"] {
      let conflict = operation == "conflict"
      for shared in [false, true] {
        let gate = RevalidationGate()
        let fixture = try await Fixture(useNativeSession: true, initialUntracked: true,
          revalidationGate: gate, initialConflict: conflict, useSharedManualRefresh: shared)
        defer { gate.resume(); fixture.close() }
        let harness = try XCTUnwrap(fixture.nativeHarness)
        let session = try XCTUnwrap(harness.session)
        await fixture.model.pendingProjectionTask?.value
        if conflict { await session.state.prepareConflicts() }
        if operation == "hunk" { try await fixture.finishNativeDelivery() }
        harness.observedPath = "Old.txt"
        gate.armed = true
        if conflict {
          let preview = try XCTUnwrap(session.state.conflictPreview.conflicts["Value.txt"])
          session.state.performConflict(.accept(regionID: preview.snapshot.document.regions[0].id,
            choice: .incoming), path: "Value.txt")
        } else if operation == "hunk" {
          let identity = try fixture.identity()
          let file = try XCTUnwrap(fixture.model.lastSafeDocument?.files.first { $0.displayPath == "Value.txt" })
          XCTAssertNil(fixture.model.startNativeMutation(.hunk(file, try XCTUnwrap(file.hunks?.first)), identity: identity))
        } else {
          let row = try XCTUnwrap(session.state.rows.first { $0.path == "Value.txt" })
          try XCTUnwrap(session.state.checkboxAction(for: row))()
        }
        try await fixture.wait { gate.waiting }
        await fixture.model.pendingProjectionTask?.value
        XCTAssertTrue(session.state.rows.first { $0.path == "Old.txt" }?.canStage == true)
        gate.resume()
        try await fixture.wait {
          fixture.model.mutationTasks.isEmpty && fixture.model.nativeConflictTask == nil
            && fixture.model.pendingFileOperations.isEmpty && session.state.conflictPreview.conflictBusy.isEmpty
        }
        await fixture.model.pendingProjectionTask?.value
        XCTAssertFalse(harness.deliveredCheckboxAvailability.isEmpty)
        XCTAssertTrue(harness.deliveredCheckboxAvailability.allSatisfy { $0 }, "Every installed document must retain sibling authority: \(harness.deliveryDiagnostics)")
      }
    }
  }

  func testTransientMutationRefreshFailureRetainsSiblingCheckboxAuthority() async throws {
    for statusFailure in [false, true] {
      let gate = RevalidationGate()
      let fixture = try await Fixture(useNativeSession: true, initialUntracked: true,
        revalidationGate: gate, mutationStatusFailure: statusFailure)
      defer { gate.resume(); fixture.close() }
      let harness = try XCTUnwrap(fixture.nativeHarness)
      await fixture.model.pendingProjectionTask?.value
      harness.observedPath = "Old.txt"
      gate.armed = !statusFailure
      gate.failAcquisition = !statusFailure
      let action = try XCTUnwrap(fixture.model.currentSnapshot?.fileActionsByID.values.first {
        $0.path.rawValue == "Value.txt" && $0.operation == .stage
      })
      XCTAssertTrue(fixture.model.invokeFileAction(action.actionID))
      if !statusFailure { try await fixture.wait { gate.waiting }; gate.resume() }
      try await fixture.wait { fixture.model.mutationTasks.isEmpty }
      await fixture.model.pendingProjectionTask?.value
      XCTAssertNotNil(fixture.model.inlineFailure)
      XCTAssertTrue(harness.deliveredCheckboxAvailability.allSatisfy { $0 })
      XCTAssertTrue(try fixture.git(["diff", "--cached", "--name-only"]).contains("Value.txt"))
    }
  }

  func testExecutionInvalidatingMutationRefreshDisablesQueuedSiblingUntilRetry() async throws {
    for code in [GitErrorCode.repoUnavailable, .pathMissing] {
      let gate = RevalidationGate()
      let fixture = try await Fixture(initialUntracked: true, conflictWriteGate: gate, mutationStatusError: code)
      defer { gate.resume(); fixture.close() }
      let model = fixture.model
      let first = try XCTUnwrap(model.currentSnapshot?.fileActionsByID.values.first { $0.path.rawValue == "Value.txt" && $0.operation == .stage })
      gate.armed = true
      XCTAssertTrue(model.invokeFileAction(first.actionID))
      try await fixture.wait { gate.waiting }
      let sibling = try XCTUnwrap(model.currentSnapshot?.fileActionsByID.values.first { $0.path.rawValue == "Old.txt" && $0.operation == .stage })
      XCTAssertTrue(model.invokeFileAction(sibling.actionID))
      gate.resume()
      try await fixture.wait { model.mutationTasks.isEmpty }
      XCTAssertTrue(model.pendingFileOperations.isEmpty)
      XCTAssertTrue(model.nativeExecutionInvalidated)
      XCTAssertEqual(model.presentationState, .failure)
      XCTAssertNil(try model.nativeSupport(identity: fixture.identity()) { _, _, _ in nil })
      XCTAssertFalse(try fixture.git(["diff", "--cached", "--name-only"]).contains("Old.txt"))
      model.refresh()
      await model.awaitNativeRefreshPublication()
      XCTAssertFalse(model.nativeExecutionInvalidated)
      XCTAssertTrue(try XCTUnwrap(model.nativeSupport(identity: fixture.identity()) { _, _, _ in nil }).canMutate)
    }
  }

  func testRetainedRevertConfirmationAllowsUnrelatedRefreshAndRefusesChangedContent() async throws {
    let fixture = try await Fixture(initialUntracked: true)
    defer { fixture.close() }
    let model = fixture.model
    let support = try XCTUnwrap(model.nativeSupport(identity: fixture.identity()) { _, _, _ in nil })
    let selected = try XCTUnwrap(support.context.snapshot?.workingTree.changedFiles.filter { $0.path == "Value.txt" })
    let revert = try XCTUnwrap(support.provider.revert)
    try "unrelated new bytes\n".write(to: fixture.root.appendingPathComponent("Old.txt"), atomically: true, encoding: .utf8)
    try await fixture.automaticRefresh()
    XCTAssertNil(revert(support.context, selected))
    try await fixture.wait { model.mutationTasks.isEmpty }
    XCTAssertFalse(try fixture.git(["diff", "--name-only"]).contains("Value.txt"))
  }

  func testRetainedRevertConfirmationRefusesOutsideEditToUnstagedLaneOfPartlyStagedFile() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let path = fixture.root.appendingPathComponent("Value.txt")
    try fixture.git(["add", "Value.txt"])
    try (String(contentsOf: path, encoding: .utf8) + "confirmed unstaged\n").write(to: path, atomically: true, encoding: .utf8)
    try await fixture.automaticRefresh()
    XCTAssertEqual(model.lastSafeDocument?.files.filter { $0.displayPath == "Value.txt" }.map(\.lane), [.staged, .unstaged])
    let support = try XCTUnwrap(model.nativeSupport(identity: fixture.identity()) { _, _, _ in nil })
    let selected = try XCTUnwrap(support.context.snapshot?.workingTree.changedFiles.filter { $0.path == "Value.txt" })
    let revert = try XCTUnwrap(support.provider.revert)
    let edited = try String(contentsOf: path, encoding: .utf8)
      .replacingOccurrences(of: "confirmed unstaged", with: "outside edit")
    try edited.write(to: path, atomically: true, encoding: .utf8)
    try await fixture.automaticRefresh()
    XCTAssertNotNil(revert(support.context, selected), "The staged lane is unchanged but the unstaged lane is not")
    try await fixture.wait { model.mutationTasks.isEmpty }
    XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), edited)
  }

  func testReviewFilePublishesFreshBytesToAcceptedModelBeforeReturning() async throws {
    let fixture = try await Fixture(useNativeSession: true)
    defer { fixture.close() }
    try await fixture.finishNativeDelivery()
    let session = try XCTUnwrap(fixture.nativeHarness?.session)
    let support = try XCTUnwrap(session.state.support)
    let path = fixture.root.appendingPathComponent("Value.txt")
    let changed = try String(contentsOf: path, encoding: .utf8).replacingOccurrences(of: "changed ten", with: "review fresh bytes")
    try changed.write(to: path, atomically: true, encoding: .utf8)
    let files = try await XCTUnwrap(support.reviewFile)(RepositoryRelativePath("Value.txt"))
    XCTAssertEqual(files.map(\.lane), [.unstaged])
    XCTAssertEqual(fixture.model.baseSnapshot?.document.files.filter { $0.displayPath == "Value.txt" }, files)
    XCTAssertEqual(session.state.document?.files.filter { $0.displayPath == "Value.txt" }, files)
    XCTAssertTrue(files.flatMap { $0.hunks ?? [] }.flatMap(\.lines).contains { $0.content.contains("review fresh bytes") })
  }

  func testNativeConflictRejectsStaleAuthorityAndSharedUncertainOutcomeBlock() async throws {
    let fixture = try await Fixture(initialConflict: true)
    defer { fixture.close() }
    let store = GitFocusedRepoRuntimeStore(repositoryRefreshService: fixture.bundle.refresh,
      repositoryMutationService: fixture.bundle.mutation, traceRecorder: nil)
    let model = fixture.model
    let identity = try fixture.identity()
    let support = try XCTUnwrap(model.nativeSupport(identity: identity, conflictStore: store) { _, _, _ in nil })
    let initial = try await XCTUnwrap(support.provider.conflictFile)(support.context, "Value.txt")
    let key = GitConflictFileKey(repositoryID: fixture.bundle.repositoryID, path: "Value.txt")
    store.conflictSession.blocked.insert(key)
    let blocked = try await XCTUnwrap(support.provider.conflictFile)(support.context, "Value.txt")
    XCTAssertTrue(blocked.isBlocked)
    do {
      _ = try await XCTUnwrap(support.provider.conflictAction)(support.context, initial.snapshot, .undo)
      XCTFail("Shared uncertain outcome must block native actions")
    } catch { XCTAssertEqual(error as? GitConflictServiceError, .outcomeUncertain) }
    await model.refreshTask?.value
    do {
      _ = try await XCTUnwrap(support.provider.conflictAction)(support.context, initial.snapshot,
        .accept(regionID: initial.snapshot.document.regions[0].id, choice: .incoming))
      XCTFail("Old renderer authority must not write after refresh")
    } catch { XCTAssertEqual(error as? GitConflictServiceError, .contextChanged) }
    XCTAssertEqual(try Data(contentsOf: fixture.root.appendingPathComponent("Value.txt")), initial.snapshot.document.data)
  }

  @MainActor
  private final class NativeSessionHarness: DiffRendererRuntimeSessionCreating, DiffRendererIntentConsuming {
    weak var model: DiffPaneRuntimeModel?
    weak var session: NativeDiffPaneSession?
    var conflictStore: GitFocusedRepoRuntimeStore?
    var observedPath: String?
    var deliveredCheckboxAvailability: [Bool] = []
    var deliveryDiagnostics: [String] = []

    func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
      let session = NativeDiffPaneSession(paneID: paneID, intentConsumer: self, dispatch: unavailableDiffDispatch,
        supportProvider: { [weak self] identity in
          guard let self else { return nil }
          let support = self.model?.nativeSupport(identity: identity, conflictStore: self.conflictStore) { _, _, _ in nil }
          if let path = self.observedPath {
            let row = self.session?.state.document?.fileRail?.rows.first { $0.path.rawValue == path }
            self.deliveryDiagnostics.append("phase=\(String(describing: self.model?.presentationState)) support=\(support != nil) mutate=\(support?.canMutate == true) bulk=\(support?.isBulkOperationPending == true) row=\(row != nil) pending=\(row?.isPending == true) action=\(row?.stageActionID != nil)")
            self.deliveredCheckboxAvailability.append(support?.canMutate == true && support?.isBulkOperationPending == false
              && row?.isPending == false && row?.stageActionID != nil)
          }
          return support
        })
      self.session = session
      return session
    }

    func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async {
      _ = model?.consumeRendererIntent(intent, identity: identity)
    }
  }

  @MainActor
  private final class ExecutionGate {
    var waiting = false
    var returnUnavailable = false
    var continuation: CheckedContinuation<Void, Never>?
    func suspend() async {
      waiting = true
      await withCheckedContinuation { continuation = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
  }

  @MainActor
  private final class Fixture {
    let root: URL
    let model: DiffPaneRuntimeModel
    let bundle: GitRepositoryServiceBundle
    let nativeHarness: NativeSessionHarness?
    let sharedRuntime: DiffPaneSharedRefreshRuntimeProbe?

    private struct TemplateKey: Hashable {
      let initialConflict: Bool
      let twoConflictRegions: Bool
      let initialUntracked: Bool
    }
    private static var templateRepositories: [TemplateKey: URL] = [:]

    private static func templateRepository(for key: TemplateKey) throws -> URL {
      if let existing = templateRepositories[key], FileManager.default.fileExists(atPath: existing.path) {
        return existing
      }
      let template = FileManager.default.temporaryDirectory
        .appendingPathComponent("ibudo-native-support-template-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
      try Self.git(template, ["init", "-q"])
      try Self.git(template, ["config", "user.name", "Tests"])
      try Self.git(template, ["config", "user.email", "tests@example.invalid"])
      let path = template.appendingPathComponent("Value.txt")
      var lines = (1...45).map { "line \($0)" }
      try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
      try Self.git(template, ["add", "Value.txt"])
      try Self.git(template, ["commit", "-qm", "fixture"])
      if key.initialConflict {
        try Self.git(template, ["checkout", "-qb", "incoming"])
        lines[9] = "incoming ten"
        if key.twoConflictRegions { lines[29] = "incoming thirty" }
        try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
        try Self.git(template, ["commit", "-qam", "incoming"])
        try Self.git(template, ["checkout", "-qb", "current", "HEAD~1"])
        lines[9] = "current ten"
        if key.twoConflictRegions { lines[29] = "current thirty" }
        try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
        try Self.git(template, ["commit", "-qam", "current"])
        _ = try? Self.git(template, ["merge", "incoming"])
      } else {
        lines[9] = "changed ten"
        lines[29] = "changed thirty"
        try (lines.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
      }
      if key.initialUntracked {
        try "original\n".write(to: template.appendingPathComponent("Old.txt"), atomically: true, encoding: .utf8)
      }
      templateRepositories[key] = template
      return template
    }

    init(gate: ExecutionGate? = nil, useNativeSession: Bool = false, initialUntracked: Bool = false, useProductionBinding: Bool = false, revalidationGate: RevalidationGate? = nil, submitGate: ExecutionGate? = nil, initialConflict: Bool = false, twoConflictRegions: Bool = false, conflictWriteGate: RevalidationGate? = nil, manualRefreshGate: RevalidationGate? = nil, useSharedManualRefresh: Bool = false, mutationStatusFailure: Bool = false, mutationStatusError: GitErrorCode? = nil) async throws {
      let template = try Self.templateRepository(
        for: TemplateKey(
          initialConflict: initialConflict, twoConflictRegions: twoConflictRegions,
          initialUntracked: initialUntracked))
      root = FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-native-support-\(UUID().uuidString)")
      try FileManager.default.copyItem(at: template, to: root)
      let repositoryID = GitRepositoryID(root: root.path)
      let store = GitRepositoryStore()
      let queue = GitOperationQueue(repositoryStore: store, beforeStartGateOpen: { await conflictWriteGate?.suspendIfArmed() })
      let runtime = GitRepositoryExecutionRuntime(repositoryStore: store, operationQueue: queue,
        captureRemote: { _ in throw GitWorkingTreeDiffError.commandFailed })
      let bundle = try GitRepositoryServiceBundle(localRepositoryID: repositoryID,
        repositoryStore: store, operationQueue: queue,
        contextGeneration: { _ in 1 })
      self.bundle = bundle
      nativeHarness = useNativeSession ? NativeSessionHarness() : nil
      if initialConflict {
        nativeHarness?.conflictStore = GitFocusedRepoRuntimeStore(repositoryRefreshService: bundle.refresh,
          repositoryMutationService: bundle.mutation, traceRecorder: nil)
      }
      let resolve: (@MainActor @Sendable (PaneContentID) async -> GitRepositoryServiceBundle?)?
      let bind: (@MainActor @Sendable (PaneContentID, DiffPaneContext) -> GitRepositoryServiceBundle?)?
      let native: (@MainActor @Sendable () async -> GitRepositoryServiceBundle?)?
      if useProductionBinding {
        resolve = { await runtime.resolveCapturedBundle(for: $0) }
        bind = { runtime.bindCapturedSource(for: $1, paneID: $0) }
        native = nil
      } else {
        resolve = nil
        bind = nil
        native = {
          if let gate { await gate.suspend(); if gate.returnUnavailable { return nil } }
          return bundle
        }
      }
      sharedRuntime = submitGate == nil && !useSharedManualRefresh ? nil : DiffPaneSharedRefreshRuntimeProbe(prepareForMutation: {})
      let refreshHarness = nativeHarness
      let bridge = sharedRuntime.map { runtime in
        let bridge = DiffPaneSharedRefreshBridge()
        bridge.bind(runtime)
        return bridge
      }
      let dependencies = DiffPaneRuntimeDependencies(
        fileOperationBoundary: { runtime.bindOperation($0, bundle: $1) },
        executionIsCurrent: { runtime.isCurrent($0) },
        operationExecution: { runtime.operationBundle(for: $0) },
        resolveExecution: resolve, bindExecution: bind, resolveNativeExecution: native,
        refreshStatus: { root, operation in
          if operation == nil { await manualRefreshGate?.suspendIfArmed() }
          if operation != nil, let mutationStatusError {
            throw GitContractError(code: mutationStatusError, repoRoot: root, operationFamily: .stage,
              diagnosticCode: "git_test_execution_invalid", retrySuitability: .retryable, message: "Repository unavailable.")
          }
          if operation != nil, mutationStatusFailure { throw GitWorkingTreeDiffError.commandFailed }
          let result = await bundle.refresh.refresh(repoRoot: root, slices: [.workingTree], operationID: operation)
          if let error = result.error { throw error }
          guard let snapshot = result.snapshot else { throw GitWorkingTreeDiffError.commandFailed }
          return snapshot
        },
        acquireDiff: { request in
          let snapshot = useNativeSession
            ? try await bundle.workingTreeDiff.acquireMetadata(request)
            : try await bundle.workingTreeDiff.acquire(request)
          await revalidationGate?.suspendIfArmed()
          if await revalidationGate?.consumeFailure() == true { throw GitWorkingTreeDiffError.commandFailed }
          return snapshot
        },
        acquireFileDiff: { try await bundle.workingTreeDiff.acquireFiles($0, path: $1) },
        mutateFile: { action, operationID, requestID in
          switch action.operation {
          case .stage:
            return try await bundle.mutation.stageFile(repoRoot: action.repoRoot, file: action.status,
              operationID: operationID, requestID: requestID)
          case .unstage:
            return try await bundle.mutation.unstageFile(repoRoot: action.repoRoot, file: action.status,
              operationID: operationID, requestID: requestID)
          }
        },
        sharedRefreshBridge: bridge, submitSharedRefresh: { _, effect, _ in
          if useSharedManualRefresh {
            await MainActor.run {
              refreshHarness?.model?.startRefresh(operationID: effect.operationIDs.first, trigger: .mutation)
            }
          } else { await submitGate?.suspend() }
        })
      let factory: any DiffRendererRuntimeSessionCreating
      if let nativeHarness { factory = nativeHarness } else { factory = DiffPaneRuntimeSessionFactory() }
      model = DiffPaneRuntimeModel(paneContentID: "native-support",
        capturedContext: DiffPaneContext(repoRoot: root.path, repositoryID: repositoryID,
          sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "terminal",
          selectedFile: "Value.txt"),
        handle: DiffRendererRuntimeHandle(paneID: "native-support", sessionFactory: factory), dependencies: dependencies)
      nativeHarness?.model = model
      if useSharedManualRefresh {
        let refreshModel = model
        refreshModel.isVisible = true
        sharedRuntime?.requestedRefresh = { [weak refreshModel] in
          guard let refreshModel else { return Task {} }
          refreshModel.prepareSharedAcquisition(trigger: .manual)
          let receipt = GitDiffPaneRefreshReceipt(paneContentID: refreshModel.paneContentID,
            capturedRepositoryID: repositoryID, paneAcquisitionGeneration: refreshModel.generation,
            capturedSource: refreshModel.context.capturedSource)
          return Task { @MainActor [weak refreshModel] in
            await manualRefreshGate?.suspendIfArmed()
            let result = await bundle.refresh.refresh(repoRoot: repositoryID.root, slices: [.workingTree])
            refreshModel?.acceptSharedRefresh(result, receipt: receipt, slices: [.workingTree], trigger: .manual)
          }
        }
      }
      if submitGate != nil || useSharedManualRefresh { model.startRefresh(operationID: nil, trigger: .automaticRestore) }
      else { model.load() }
      try await wait { self.model.presentationState == .ready }
    }

    /// A read-only Diff pane on the same repository.
    func capturedModel(_ source: CapturedDiffSource) -> DiffPaneRuntimeModel {
      let bundle = bundle
      return DiffPaneRuntimeModel(paneContentID: "captured",
        capturedContext: DiffPaneContext(repoRoot: root.path, repositoryID: bundle.repositoryID,
          sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "terminal",
          capturedSource: source),
        handle: DiffRendererRuntimeHandle(paneID: "captured", sessionFactory: DiffPaneRuntimeSessionFactory()),
        dependencies: DiffPaneRuntimeDependencies(
          resolveNativeExecution: { bundle },
          refreshStatus: { _, _ in throw GitWorkingTreeDiffError.commandFailed },
          acquireDiff: { _ in throw GitWorkingTreeDiffError.commandFailed },
          acquireCapturedDiff: { try await bundle.capturedDiff.acquire($0) },
          resolveCurrentStashEntry: { _, objectID, _ in
            guard case .stash(let ref, _) = source else { return nil }
            return GitStashEntry(ref: ref, index: 0, objectID: objectID, subject: "", branchName: nil, createdAt: nil)
          },
          mutateFile: { _, _, _ in throw GitWorkingTreeDiffError.commandFailed }))
    }

    func automaticRefresh(changedPaths: GitChangedPaths = .all) async throws {
      let outcome = await bundle.refresh.refresh(repoRoot: root.path, slices: [.workingTree])
      if let error = outcome.error { throw error }
      let status = try XCTUnwrap(outcome.snapshot)
      model.enqueueAutomaticRefresh(status: status, executionReceipt: nil, changedPaths: changedPaths)
      await model.automaticRefreshTask?.value
    }

    func finishNativeDelivery() async throws {
      try await wait {
        self.model.lastSafeDocument?.files.allSatisfy { $0.loadState == nil } == true
          && self.model.fileDiffTasks.isEmpty && self.model.pendingFileUpdateTasks.isEmpty
      }
      await model.pendingProjectionTask?.value
      await nativeHarness?.session?.state.statisticsTask?.value
    }

    func identity() throws -> DiffRendererIdentity {
      DiffRendererIdentity(requestID: try XCTUnwrap(model.presentedRequestID).rawValue,
        paneID: model.paneContentID.rawValue, documentID: try XCTUnwrap(model.lastSafeDocument).documentID,
        generation: model.generation)
    }

    func wait(_ predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(30))
      while !predicate() {
        guard ContinuousClock.now < deadline else { throw GitWorkingTreeDiffError.timeout }
        try await Task.sleep(for: .milliseconds(5))
      }
    }

    func close() {
      model.cancel()
      nativeHarness?.session?.state.release()
      try? FileManager.default.removeItem(at: root)
    }
    func git(_ arguments: [String]) throws -> String { try Self.git(root, arguments) }

    private static let resolvedGitURL: URL = {
      let process = Process()
      let output = Pipe()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
      process.arguments = ["--find", "git"]
      process.standardOutput = output
      process.standardError = Pipe()
      if (try? process.run()) != nil {
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0,
          let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !path.isEmpty
        {
          return URL(fileURLWithPath: path)
        }
      }
      return URL(fileURLWithPath: "/usr/bin/git")
    }()

    @discardableResult
    static func git(_ root: URL, _ arguments: [String]) throws -> String {
      let process = Process()
      let output = Pipe()
      process.executableURL = resolvedGitURL
      process.arguments = ["-C", root.path] + arguments
      process.standardOutput = output
      process.standardError = Pipe()
      try process.run()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { throw GitWorkingTreeDiffError.commandFailed }
      return String(decoding: data, as: UTF8.self)
    }
  }
}
