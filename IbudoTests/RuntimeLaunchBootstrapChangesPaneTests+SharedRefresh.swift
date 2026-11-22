import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testSharedRefreshAcceptsOnlySuccessfulWorkingTreeSliceDespiteBranchFailure() async throws {
    for freshWorkingTree in [false, true] {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(repoRoot: "/captured/repo", sharedRefresh: true)
      defer { model.cancel(); harness.cancelAll() }
      model.setSharedVisibility(true)
      let demand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let receipt) = demand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      let status = harness.statusSnapshot(repoRoot: "/captured/repo")
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo", requestID: GitRequestID("branch-failure"),
            refreshGeneration: 1),
          snapshot: status,
          model: GitRepositoryStoreModel(
            repoRoot: "/captured/repo", currentSnapshot: status,
            workingTreeRefresh: GitRepositorySliceRefreshState(
              freshness: GitRepositoryStoreFreshness(lastKnownGoodUpdatedAt: Date()))),
          error: GitContractError(
            code: .commandFailed, repoRoot: "/captured/repo", operationFamily: .branch,
            diagnosticCode: "git_branch_timeout", retrySuitability: .retryable,
            message: "Branch refresh timed out."),
          successfulSlices: freshWorkingTree ? [.workingTree] : []),
        receipt: receipt, slices: [.branch, .workingTree], trigger: .watcher)

      if freshWorkingTree {
        XCTAssertNil(model.inlineFailure)
        guard model.inlineFailure == nil else { continue }
        await harness.waitForAcquisitionCount(1)
        harness.completeNext(with: harness.snapshot(generation: model.generation, paths: ["One.swift"]))
        await harness.waitUntil { model.presentationState == .ready }
        XCTAssertNil(model.inlineFailure)
      } else {
        XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_branch_timeout")
        XCTAssertTrue(harness.acquisitionRequests.isEmpty)
      }
    }
  }

  func testUncertainFileActionReportsFailureAndRefreshes() async throws {
    let harness = ChangesPaneRuntimeHarness()
    harness.mutationCompletion = GitOperationCompletion(
      refreshDomains: [.status],
      commandStartedDisposition: .failed(GitErrorClassifier.uncertainOutcome(repoRoot: "/captured/repo", family: .stage)),
      commandStartObserved: false, outcomeUncertain: true)
    let model = harness.makeModel(repoRoot: "/captured/repo")
    defer { model.cancel(); harness.cancelAll() }
    model.load()
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(generation: 1, paths: ["One.swift"], includeStageAction: true)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.presentationState == .ready }
    let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)
    XCTAssertTrue(model.invokeFileAction(actionID))
    await harness.waitForMutation()
    harness.completeMutation()
    await harness.waitForAcquisitionCount(2)
    harness.completeNext(with: harness.snapshot(
      generation: try XCTUnwrap(harness.acquisitionRequests.last).generation,
      paths: ["One.swift"], includeStageAction: true))
    await harness.waitUntil { model.mutationTasks.isEmpty }
    XCTAssertEqual(harness.fileActionFailureCount, 1)
    XCTAssertEqual(model.inlineFailure?.diagnosticCode, "git_outcome_uncertain")
    XCTAssertTrue(harness.diagnostics.contains { $0.phase == .fileAction && $0.result == .failed })
    XCTAssertFalse(harness.diagnostics.contains { $0.phase == .fileAction && $0.result == .succeeded })
  }

  func testFileActionMarksPendingAndRefreshesAfterSuccess() async throws {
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

    model.invokeFileAction(actionID)
    await harness.waitUntil { model.presentationState == .pending }
    await harness.waitForMutation()
    harness.completeMutation()
    await harness.waitForAcquisitionCount(2)
    let refreshed = harness.snapshot(
      generation: try XCTUnwrap(harness.acquisitionRequests.last).generation,
      paths: ["One.swift"], includeUnstageAction: true,
      stagedState: .staged, lane: .staged)
    harness.completeNext(with: refreshed)
    await model.nativeActionTail?.value
    XCTAssertEqual(model.presentationState, .ready)

    XCTAssertEqual(harness.mutatedRepoRoots, ["/captured/repo"])
    XCTAssertEqual(harness.refreshedRepoRoots.count, 2)
    XCTAssertEqual(model.lastSafeDocument?.fileRail?.rows.first?.stagedState, .staged)
    XCTAssertNil(model.lastSafeDocument?.fileRail?.rows.first?.stageActionID)
    let unstageActionID = try XCTUnwrap(
      model.lastSafeDocument?.fileRail?.rows.first?.unstageActionID)
    XCTAssertEqual(model.fileAction(unstageActionID)?.operation, .unstage)
    XCTAssertEqual(model.fileAction(unstageActionID)?.isEligible, true)
    XCTAssertEqual(model.lastSafeDocument?.files.first?.lane, .staged)
  }

  func testClosingPaneKeepsStartedSharedMutationCompletionRoutingAlive() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let repositoryID = GitRepositoryID(root: "/captured/repo")
    let recorder = ChangesPaneRemainingConsumerRecorder()
    let subscription = ChangesPaneRemainingConsumerSubscription()
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in
        try ChangesPaneRemainingConsumerSubscription.layout(repositoryID: repositoryID)
      },
      startWatching: { _ in subscription },
      submit: { repositoryID, effect, receipts in
        await recorder.append(
          repositoryID: repositoryID,
          effect: effect,
          receipts: receipts
        )
      },
      removeAllDemand: { _ in }
    )
    let sidebarReceipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: "terminal",
      resolvedContextGeneration: 1,
      terminalProviderGeneration: nil,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    let sidebarDemand = try GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:workspace:tab:terminal"),
      repositoryID: repositoryID,
      source: .sidebar(sidebarReceipt)
    )
    await coordinator.reconcileSidebarDemands([sidebarDemand])
    await recorder.clear()
    defer {
      Task { await coordinator.stop() }
    }
    let model = harness.makeModel(
      repoRoot: "/captured/repo",
      selectedFile: "One.swift",
      sharedRefresh: true,
      submitSharedRefresh: { repositoryID, effect, receipts in
        await coordinator.submitImmediate(repositoryID: repositoryID, effect: effect, consumerReceipts: receipts)
      }
    )

    model.setSharedVisibility(true)
    let demand = try XCTUnwrap(model.sharedRefreshDemand)
    guard case .changesPane(let receipt) = demand.source else {
      return XCTFail("Expected Changes receipt.")
    }
    model.acceptSharedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: "/captured/repo",
          requestID: GitRequestID("shared-status"),
          refreshGeneration: 1
        ),
        snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
        model: nil,
        error: nil
      ),
      receipt: receipt,
      slices: [.workingTree],
      trigger: .context
    )
    await harness.waitForAcquisitionCount(1)
    let snapshot = harness.snapshot(
      generation: 1,
      paths: ["One.swift"],
      includeStageAction: true
    )
    let actionID = try XCTUnwrap(snapshot.document.fileRail?.rows.first?.stageActionID)
    harness.completeNext(with: snapshot)
    await harness.waitUntil { model.fileAction(actionID) != nil }

    XCTAssertTrue(model.invokeFileAction(actionID))
    await harness.waitForMutation()
    model.cancel()
    harness.completeMutation()
    await harness.waitUntil { harness.submittedRefreshEffects.count == 1 }
    await recorder.waitForSubmission()

    let operationID = try XCTUnwrap(harness.mutationOperationIDs.first)
    let submissions = await recorder.submissions
    XCTAssertEqual(harness.sharedMutationPreparationCount, 1)
    XCTAssertEqual(
      harness.submittedRefreshEffects,
      [
        GitRefreshRoutingPolicy.effect(
          for: [.status],
          operationID: operationID,
          operationFamily: .stage
        )
      ]
    )
    XCTAssertEqual(submissions.count, 1)
    XCTAssertEqual(submissions.first?.repositoryID, repositoryID)
    XCTAssertEqual(submissions.first?.effect, harness.submittedRefreshEffects.first)
    XCTAssertEqual(submissions.first?.receipts, [.sidebar(sidebarReceipt)])
    XCTAssertTrue(model.isClosed)
    harness.cancelAll()
    await coordinator.stop()
  }

  func testMutationRefreshFailurePreservesQueuedFileIntents() async throws {
    for failurePhase in ChangesPaneMutationRefreshFailurePhase.allCases {
      let harness = ChangesPaneRuntimeHarness()
      var releaseRefresh: CheckedContinuation<Void, Never>?
      var refreshSubmitted = false
      let model = harness.makeModel(
        repoRoot: "/captured/repo",
        selectedFile: "One.swift",
        sharedRefresh: true,
        submitSharedRefresh: { _, _, _ in
          await withCheckedContinuation { releaseRefresh = $0; refreshSubmitted = true }
        }
      )
      defer {
        model.cancel()
        releaseRefresh?.resume()
        releaseRefresh = nil
        harness.cancelAll()
      }

      model.setSharedVisibility(true)
      let initialDemand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let initialReceipt) = initialDemand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo",
            requestID: GitRequestID("initial-status"),
            refreshGeneration: 1
          ),
          snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
          model: nil,
          error: nil
        ),
        receipt: initialReceipt,
        slices: [.workingTree],
        trigger: .context
      )
      await harness.waitForAcquisitionCount(1)
      let snapshot = harness.snapshot(
        generation: 1,
        paths: ["One.swift", "Two.swift"],
        includeStageAction: true
      )
      harness.completeNext(with: snapshot)
      await harness.waitUntil { model.presentationState == .ready }
      let actionIDs = try XCTUnwrap(snapshot.document.fileRail).rows.compactMap(\.stageActionID)
      XCTAssertEqual(actionIDs.count, 2)
      XCTAssertTrue(model.invokeFileAction(actionIDs[0]))
      XCTAssertTrue(model.invokeFileAction(actionIDs[1]))
      await harness.waitForMutationCount(1)
      XCTAssertEqual(harness.mutationOperationIDs.count, 1, "The second intent must wait for the first refresh")
      XCTAssertEqual(model.pendingFileOperations.count, 2)
      harness.completeMutation(at: 0)
      await harness.waitUntil { refreshSubmitted }
      model.prepareSharedAcquisition(trigger: .mutation)
      let refreshDemand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let refreshReceipt) = refreshDemand.source else {
        return XCTFail("Expected Changes receipt.")
      }

      switch failurePhase {
      case .sharedStatus:
        model.acceptSharedRefresh(
          nil,
          receipt: refreshReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
      case .paneDiff:
        model.acceptSharedRefresh(
          GitRepositoryRefreshOutcome(
            request: GitRefreshRequest(
              repoRoot: "/captured/repo",
              requestID: GitRequestID("mutation-status"),
              refreshGeneration: 2
            ),
            snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
            model: nil,
            error: nil
          ),
          receipt: refreshReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
        await harness.waitForAcquisitionCount(2)
        harness.failNext()
      case .renderer:
        model.acceptSharedRefresh(
          GitRepositoryRefreshOutcome(
            request: GitRefreshRequest(
              repoRoot: "/captured/repo",
              requestID: GitRequestID("mutation-status"),
              refreshGeneration: 2
            ),
            snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
            model: nil,
            error: nil
          ),
          receipt: refreshReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
        await harness.waitForAcquisitionCount(2)
        let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
        session.failNextRender()
        harness.completeNext(
          with: harness.snapshot(
            generation: try XCTUnwrap(harness.acquisitionRequests.last).generation,
            paths: ["One.swift", "Two.swift", "Three.swift"]
          )
        )
      case .unavailableRepository:
        model.acceptSharedRefresh(
          GitRepositoryRefreshOutcome(
            request: GitRefreshRequest(
              repoRoot: "/captured/repo",
              requestID: GitRequestID("mutation-status"),
              refreshGeneration: 2
            ),
            snapshot: GitRepositorySnapshot(
              repositoryID: GitRepositoryID(root: "/captured/repo"),
              displayName: "repo",
              availability: GitRepositoryAvailability(state: .unavailable)
            ),
            model: nil,
            error: nil
          ),
          receipt: refreshReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
      }

      if failurePhase == .sharedStatus {
        await harness.waitUntil {
          harness.diagnostics.contains {
            $0.phase == .sharedStatus && $0.result == .cancelled
          }
        }
        XCTAssertNil(model.inlineFailure)
        XCTAssertTrue(
          harness.diagnostics.contains {
            $0.phase == .sharedStatus && $0.result == .cancelled
          }
        )
      } else {
        await harness.waitUntil { model.inlineFailure != nil }
      }
      XCTAssertEqual(model.pendingFileOperations.count, 2, failurePhase.rawValue)
      XCTAssertTrue(model.pendingFileOperations.values.contains {
        $0.paths.contains(RepositoryRelativePath(rawValue: "Two.swift")!)
      }, "An older refresh failure must preserve the queued file intent")
      XCTAssertEqual(harness.mutationOperationIDs.count, 1, "A queued write cannot run before refresh completes")
      XCTAssertEqual(
        model.presentationState, failurePhase == .unavailableRepository ? .failure : .pending,
        failurePhase.rawValue)
      model.cancel()
      harness.cancelAll()
    }
  }

  func testMutationSharedRefreshFailuresRecordOneChangesActivity() async throws {
    for failurePhase in ChangesPaneMutationRefreshFailurePhase.allCases {
      let harness = ChangesPaneRuntimeHarness()
      let model = harness.makeModel(
        repoRoot: "/captured/repo",
        sharedRefresh: true
      )
      defer {
        model.cancel()
        harness.cancelAll()
      }

      model.setSharedVisibility(true)
      let initialDemand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let initialReceipt) = initialDemand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      model.acceptSharedRefresh(
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: "/captured/repo",
            requestID: GitRequestID("initial-status"),
            refreshGeneration: 1
          ),
          snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
          model: nil,
          error: nil
        ),
        receipt: initialReceipt,
        slices: [.workingTree],
        trigger: .context
      )
      await harness.waitForAcquisitionCount(1)
      harness.completeNext(
        with: harness.snapshot(generation: 1, paths: ["One.swift"])
      )
      await harness.waitUntil { model.presentationState == .ready }

      model.prepareSharedAcquisition(trigger: .mutation)
      let mutationDemand = try XCTUnwrap(model.sharedRefreshDemand)
      guard case .changesPane(let mutationReceipt) = mutationDemand.source else {
        return XCTFail("Expected Changes receipt.")
      }
      let mutationStatus = GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: "/captured/repo",
          requestID: GitRequestID("mutation-status"),
          refreshGeneration: 2
        ),
        snapshot: harness.statusSnapshot(repoRoot: "/captured/repo"),
        model: nil,
        error: nil
      )

      switch failurePhase {
      case .sharedStatus:
        model.acceptSharedRefresh(
          GitRepositoryRefreshOutcome(
            request: mutationStatus.request,
            snapshot: nil,
            model: nil,
            error: GitContractError(
              code: .commandFailed,
              repoRoot: "/captured/repo",
              operationFamily: .status,
              diagnosticCode: "git_status_failed",
              retrySuitability: .retryable,
              message: "Status failed."
            )
          ),
          receipt: mutationReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
      case .paneDiff:
        model.acceptSharedRefresh(
          mutationStatus,
          receipt: mutationReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
        await harness.waitForAcquisitionCount(2)
        harness.failNext()
      case .renderer:
        model.acceptSharedRefresh(
          mutationStatus,
          receipt: mutationReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
        await harness.waitForAcquisitionCount(2)
        let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
        session.failNextRender()
        harness.completeNext(
          with: harness.snapshot(
            generation: try XCTUnwrap(harness.acquisitionRequests.last).generation,
            paths: ["One.swift", "Two.swift"])
        )
      case .unavailableRepository:
        model.acceptSharedRefresh(
          GitRepositoryRefreshOutcome(
            request: mutationStatus.request,
            snapshot: GitRepositorySnapshot(
              repositoryID: GitRepositoryID(root: "/captured/repo"),
              displayName: "repo",
              availability: GitRepositoryAvailability(state: .unavailable)
            ),
            model: nil,
            error: nil
          ),
          receipt: mutationReceipt,
          slices: [.workingTree],
          trigger: .mutation
        )
      }

      await harness.waitUntil { harness.acquisitionFailureCount == 1 }
      for _ in 0..<20 { await Task.yield() }
      XCTAssertEqual(harness.acquisitionFailureCount, 1, failurePhase.rawValue)
    }
  }
}

private enum ChangesPaneMutationRefreshFailurePhase: String, CaseIterable {
  case sharedStatus
  case paneDiff
  case renderer
  case unavailableRepository
}

@MainActor
final class ChangesPaneSharedRefreshRuntimeProbe: ChangesPaneSharedRefreshRuntime {
  private(set) var requests: [GitRepositoryRefreshTrigger] = []
  var onReconcileDemands: @MainActor () -> Void = {}
  var preparedRequests: Set<GitChangesPaneRefreshReceipt> = []
  var beforePreparation: @MainActor () -> Void = {}
  var afterPreparation: @MainActor () async -> Void = {}
  var requestedRefresh: (@MainActor () -> Task<Void, Never>)?

  func reconcileSharedChangesDemands() { onReconcileDemands() }
  private let prepareForMutationAction: @MainActor () -> Void

  init(prepareForMutation: @escaping @MainActor () -> Void) {
    prepareForMutationAction = prepareForMutation
  }

  func requestSharedRefresh(
    for paneID: PaneContentID,
    trigger: GitRepositoryRefreshTrigger
  ) -> Task<Void, Never>? {
    requests.append(trigger)
    return requestedRefresh?()
  }

  func prepareForSharedMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async -> Set<GitChangesPaneRefreshReceipt> {
    prepareForMutationAction()
    beforePreparation()
    let requests = preparedRequests
    await afterPreparation()
    return requests
  }

  func publishSharedRefresh(
    _ result: GitCoalescedRefreshResult,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {}
}

private actor ChangesPaneRemainingConsumerRecorder {
  struct Submission: Sendable {
    let repositoryID: GitRepositoryID
    let effect: GitRepositoryRefreshEffect
    let receipts: Set<GitRefreshConsumerReceipt>
  }

  private(set) var submissions: [Submission] = []

  func append(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {
    submissions.append(
      Submission(repositoryID: repositoryID, effect: effect, receipts: receipts)
    )
  }

  func clear() {
    submissions.removeAll()
  }

  func waitForSubmission() async {
    while submissions.isEmpty {
      await Task.yield()
    }
  }
}

private final class ChangesPaneRemainingConsumerSubscription:
  GitRepositoryWatchSubscription, @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation

  init() {
    let stream = AsyncStream.makeStream(of: GitRepositoryWatchItem.self)
    items = stream.stream
    continuation = stream.continuation
  }

  func stop() {
    continuation.finish()
  }

  static func layout(repositoryID: GitRepositoryID) throws -> GitRepositoryWatchLayout {
    try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: repositoryID.root,
      worktreeGitDirectory: "\(repositoryID.root)/.git",
      commonGitDirectory: "\(repositoryID.root)/.git",
      indexPath: "\(repositoryID.root)/.git/index",
      headPath: "\(repositoryID.root)/.git/HEAD",
      refsDirectory: "\(repositoryID.root)/.git/refs",
      packedRefsPath: "\(repositoryID.root)/.git/packed-refs",
      stashRefPath: "\(repositoryID.root)/.git/refs/stash"
    )
  }
}
