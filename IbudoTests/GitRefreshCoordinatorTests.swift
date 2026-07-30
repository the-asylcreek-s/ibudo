import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@MainActor
final class GitRefreshCoordinatorTests: XCTestCase {
  func testStartsWatchBeforeCatchUpAndSharesRepositoryAcrossConsumers() async throws {
    let events = GitRefreshCoordinatorEventRecorder()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in
        await events.append("layout")
        return try Self.layout(repositoryID)
      },
      startWatching: { _ in
        await events.append("watch")
        return watch
      },
      submit: { _, effect, receipts in
        await events.append(
          "refresh:\(effect.triggers.first?.rawValue ?? "none"):\(receipts.count)")
      },
      removeAllDemand: { _ in
        await events.append("remove")
      }
    )
    let sidebar = try sidebarDemand(repositoryID)
    let changes = try changesDemand(repositoryID)

    await coordinator.reconcile(demands: [sidebar, changes])

    let values = await events.values()
    XCTAssertEqual(values, ["layout", "watch", "refresh:context:2"])
  }

  func testIndependentSidebarAndChangesReconciliationSharesOneRepositoryAcquisition()
    async throws
  {
    let refreshes = GitRefreshCoordinatorRefreshRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, effect, receipts in
        await refreshes.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcileSidebarDemands([try sidebarDemand(repositoryID)])
    await coordinator.reconcileChangesPaneDemands([try changesDemand(repositoryID)])

    let receiptCounts = await refreshes.receiptCounts()
    XCTAssertEqual(receiptCounts, [1, 2])
  }

  func testExplicitRefreshRebindsChangesReceiptWithoutExtraCatchUp() async throws {
    let refreshes = GitRefreshCoordinatorRefreshRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, effect, receipts in
        await refreshes.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcileSidebarDemands([try sidebarDemand(repositoryID)])
    await coordinator.reconcileChangesPaneDemands([try changesDemand(repositoryID)])
    await coordinator.reconcileChangesPaneDemands(
      [try changesDemand(repositoryID, generation: 1)],
      catchUp: false
    )
    await coordinator.submitImmediate(
      repositoryID: repositoryID,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.workingTree],
        invalidatesActiveDiffs: true,
        triggers: [.manual],
        requestCount: 1
      )
    )

    let effects = await refreshes.effects()
    let receiptCounts = await refreshes.receiptCounts()
    XCTAssertEqual(effects.map(\.triggers), [[.context], [.context], [.manual]])
    XCTAssertEqual(receiptCounts, [1, 2, 2])
  }

  func testInitialCatchUpIncludesEveryPresentedSlice() async throws {
    let refreshes = GitRefreshCoordinatorRefreshRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, effect, receipts in
        await refreshes.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcile(
      demands: [try sidebarDemand(repositoryID)],
      presentedSlices: [repositoryID: Set(GitRepositoryRefreshSlice.allCases)]
    )

    let effects = await refreshes.effects()
    XCTAssertEqual(effects.map(\.repositorySlices), [Set(GitRepositoryRefreshSlice.allCases)])
  }

  func testFollowedSidebarDemandIncludesBranchAlongsideWorkingTree() async throws {
    let refreshes = GitRefreshCoordinatorRefreshRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, effect, receipts in
        await refreshes.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcileSidebarDemands(
      [try sidebarDemand(repositoryID)],
      presentedSlices: [repositoryID: [.workingTree]]
    )

    let effects = await refreshes.effects()
    XCTAssertEqual(effects.map(\.repositorySlices), [[.branch, .workingTree]])
  }

  func testFinalDemandRemovalStopsWatchAndInvalidatesCoalescerOwnership() async throws {
    let events = GitRefreshCoordinatorEventRecorder()
    let watch = GitRefreshCoordinatorTestWatch(onStop: {
      Task { await events.append("stop") }
    })
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in await events.append("remove") }
    )

    await coordinator.reconcile(demands: [try sidebarDemand(repositoryID)])
    await coordinator.reconcile(demands: [])
    await Task.yield()

    let values = await events.values()
    XCTAssertEqual(Set(values), Set(["stop", "remove"]))
  }

  func testWatcherEventDuringCatchUpSubmitsTrailingWatcherWork() async throws {
    let events = GitRefreshCoordinatorEventRecorder()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, effect, _ in
        await events.append(effect.triggers.first?.rawValue ?? "none")
        if effect.triggers == [.context] {
          watch.emit(.signal(.headReplacement))
          await Task.yield()
        }
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcile(demands: [try sidebarDemand(repositoryID)])
    await events.waitForCount(2)

    let values = await events.values()
    XCTAssertEqual(values, ["context", "watcher"])
  }

  func testStreamFailureAllowsLaterReconcileToRestartWatch() async throws {
    let starts = GitRefreshCoordinatorCounter()
    let first = GitRefreshCoordinatorTestWatch()
    let second = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in
        let count = await starts.increment()
        return count == 1 ? first : second
      },
      submit: { _, _, _ in },
      removeAllDemand: { _ in }
    )
    let demand = try sidebarDemand(repositoryID)

    await coordinator.reconcile(demands: [demand])
    first.emit(.signal(.failure("closed")))
    first.finish()
    await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)
    await coordinator.reconcile(demands: [demand])

    let startCount = await starts.value()
    XCTAssertEqual(startCount, 2)
  }

  func testAddedAndReboundDemandCatchUpWithoutReinstallingWatch() async throws {
    let events = GitRefreshCoordinatorRefreshRecorder()
    let starts = GitRefreshCoordinatorCounter()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in
        _ = await starts.increment()
        return GitRefreshCoordinatorTestWatch()
      },
      submit: { _, effect, receipts in
        await events.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )
    let changes = try changesDemand(repositoryID)
    let sidebar = try sidebarDemand(repositoryID)
    let rebound = try sidebarDemand(repositoryID, contextGeneration: 2)

    await coordinator.reconcile(demands: [changes])
    await coordinator.reconcile(demands: [changes, sidebar])
    await coordinator.reconcile(demands: [changes, rebound])

    let startCount = await starts.value()
    XCTAssertEqual(startCount, 1)
    let receipts = await events.receiptCounts()
    XCTAssertEqual(receipts, [1, 2, 2])
  }

  func testRootChangedReinstallsAndSubmitsBroadPresentedCatchUp() async throws {
    let events = GitRefreshCoordinatorRefreshRecorder()
    let starts = GitRefreshCoordinatorCounter()
    let first = GitRefreshCoordinatorTestWatch()
    let second = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in
        let count = await starts.increment()
        return count == 1 ? first : second
      },
      submit: { _, effect, receipts in
        await events.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcile(
      demands: [try sidebarDemand(repositoryID)],
      presentedSlices: [repositoryID: [.workingTree, .history]]
    )
    first.emit(.signal(.rootChanged))
    await events.waitForCount(2)

    let startCount = await starts.value()
    XCTAssertEqual(startCount, 2)
    let effects = await events.effects()
    XCTAssertEqual(effects[1].repositorySlices, [.branch, .workingTree, .history])
    XCTAssertEqual(effects[1].invalidatedSlices, [.history, .stash])
    XCTAssertTrue(effects[1].invalidatesActiveDiffs)
  }

  func testWatcherEagernessUsesCurrentPresentationOnly() async throws {
    let events = GitRefreshCoordinatorRefreshRecorder()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, effect, receipts in
        await events.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcile(
      demands: [try changesDemand(repositoryID)],
      presentedSlices: [repositoryID: [.workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    watch.emit(.signal(.stashRefChanged))
    await events.waitForCount(3)

    let effects = await events.effects()
    XCTAssertEqual(effects[1].repositorySlices, [.workingTree])
    XCTAssertEqual(effects[1].invalidatedSlices, [.history])
    XCTAssertEqual(effects[2].repositorySlices, [])
    XCTAssertEqual(effects[2].invalidatedSlices, [.stash])
  }

  func testBranchWatchRefreshStopsAfterSidebarDemandIsRemoved() async throws {
    let events = GitRefreshCoordinatorRefreshRecorder()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let sidebar = try sidebarDemand(repositoryID)
    let changes = try changesDemand(repositoryID)
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, effect, receipts in
        await events.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in }
    )

    await coordinator.reconcile(
      demands: [sidebar, changes],
      presentedSlices: [repositoryID: [.branch, .workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    await events.waitForCount(2)

    await coordinator.reconcile(
      demands: [changes],
      presentedSlices: [repositoryID: [.workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    await events.waitForCount(3)

    let effects = await events.effects()
    XCTAssertEqual(effects[1].repositorySlices, [.branch, .workingTree])
    XCTAssertEqual(effects[2].repositorySlices, [.workingTree])
  }

  func testFinalRemovalWaitsForOwnershipAndWatchCleanup() async throws {
    let watch = GitRefreshCoordinatorTestWatch(finishesOnStop: false)
    let cleanup = GitRefreshCoordinatorGate()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in await cleanup.wait() }
    )
    await coordinator.reconcile(demands: [try sidebarDemand(repositoryID)])

    let removal = Task { @MainActor in
      await coordinator.reconcile(demands: [])
    }
    await cleanup.waitUntilEntered()
    XCTAssertTrue(watch.wasStopped)
    XCTAssertFalse(removal.isCancelled)

    watch.finish()
    await cleanup.open()
    await removal.value
  }

  func testChangesOnlyInvalidationsSurviveRemovalAndClearAfterPresentedCatchUp() async throws {
    let store = GitRepositoryStore()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: { request in
        let storeRequest = await store.beginRefresh(
          repoRoot: request.acquisition.repositoryID.root,
          slices: request.requestedSlices
        )
        return await store.completeRefresh(
          request: storeRequest,
          result: .success(Self.snapshot(request.acquisition.repositoryID)),
          slices: request.requestedSlices,
          ownershipLease: request.ownershipLease
        )
      }
    )
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in watch },
      submit: { repositoryID, effect, receipts in
        await coalescer.submit(
          repositoryID: repositoryID,
          effect: effect,
          consumerReceipts: receipts
        )
        await coalescer.drain(repositoryID: repositoryID)
      },
      removeAllDemand: { repositoryID in
        await coalescer.removeAllDemand(repositoryID: repositoryID)
        await coalescer.drain(repositoryID: repositoryID)
      }
    )

    await coordinator.reconcile(
      demands: [try changesDemand(repositoryID)],
      presentedSlices: [repositoryID: [.workingTree]]
    )
    watch.emit(.signal(.headReplacement))
    watch.emit(.signal(.stashRefChanged))
    let observedInvalidations = await waitForInvalidatedSlices(
      [.history, .stash],
      in: store,
      repositoryID: repositoryID
    )
    XCTAssertTrue(observedInvalidations)
    await coordinator.reconcile(demands: [])

    let invalidatedAfterClose = await store.model(for: repositoryID.root)?.invalidatedSlices
    XCTAssertEqual(invalidatedAfterClose, [.history, .stash])

    await coordinator.submitImmediate(
      repositoryID: repositoryID,
      trigger: .manual,
      slices: [.history, .stash],
      consumerReceipts: []
    )
    let invalidatedAfterCatchUp = await store.model(for: repositoryID.root)?.invalidatedSlices
    XCTAssertEqual(invalidatedAfterCatchUp, [])
  }

  func testNewerReconcileSupersedesGatedOlderMultiRepositorySnapshot() async throws {
    let gate = GitRefreshCoordinatorGate()
    let events = GitRefreshCoordinatorEventRecorder()
    let oldRepository = GitRepositoryID(root: "/tmp/old")
    let visibleRepository = GitRepositoryID(root: "/tmp/visible")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in
        if repositoryID == oldRepository {
          await gate.wait()
        }
        return try Self.layout(repositoryID)
      },
      startWatching: { layout in
        await events.append("watch:\(layout.repositoryID.root)")
        return GitRefreshCoordinatorTestWatch()
      },
      submit: { repositoryID, _, _ in
        await events.append("refresh:\(repositoryID.root)")
      },
      removeAllDemand: { repositoryID in
        await events.append("remove:\(repositoryID.root)")
      }
    )
    let olderDemands = [
      try sidebarDemand(oldRepository),
      try sidebarDemand(visibleRepository),
    ]

    let older = Task { @MainActor in
      await coordinator.reconcile(demands: Set(olderDemands))
    }
    await gate.waitUntilEntered()
    await coordinator.reconcile(demands: [try sidebarDemand(visibleRepository)])
    await gate.open()
    await older.value

    let values = await events.values()
    XCTAssertFalse(values.contains("watch:\(oldRepository.root)"))
    XCTAssertFalse(values.contains("refresh:\(oldRepository.root)"))
    XCTAssertEqual(values.filter { $0 == "watch:\(visibleRepository.root)" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "refresh:\(visibleRepository.root)" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "remove:\(oldRepository.root)" }.count, 1)
  }

  func testNewerSameRepositoryReconcileTakesOverGatedInstall() async throws {
    let gate = GitRefreshCoordinatorGate()
    let resolutions = GitRefreshCoordinatorCounter()
    let events = GitRefreshCoordinatorEventRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in
        if await resolutions.increment() == 1 {
          await gate.wait()
        }
        return try Self.layout(repositoryID)
      },
      startWatching: { _ in
        await events.append("watch")
        return GitRefreshCoordinatorTestWatch()
      },
      submit: { _, _, _ in await events.append("refresh") },
      removeAllDemand: { _ in }
    )
    let demand = try sidebarDemand(repositoryID)

    let older = Task { @MainActor in
      await coordinator.reconcile(demands: [demand])
    }
    await gate.waitUntilEntered()
    await coordinator.reconcile(demands: [demand])
    await gate.open()
    await older.value

    let values = await events.values()
    let resolutionCount = await resolutions.value()
    XCTAssertEqual(resolutionCount, 2)
    XCTAssertEqual(values.filter { $0 == "watch" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "refresh" }.count, 1)
  }

  func testStopSupersedesInFlightWatchStartAndRejectsFutureReconcile() async throws {
    let startGate = GitRefreshCoordinatorGate()
    let cleanupGate = GitRefreshCoordinatorGate()
    let events = GitRefreshCoordinatorEventRecorder()
    let watch = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in
        await startGate.wait()
        await events.append("watch-returned")
        return watch
      },
      submit: { _, _, _ in await events.append("refresh") },
      removeAllDemand: { _ in
        await events.append("remove")
        await cleanupGate.wait()
      }
    )
    let demand = try sidebarDemand(repositoryID)

    let reconcile = Task { @MainActor in
      await coordinator.reconcile(demands: [demand])
    }
    await startGate.waitUntilEntered()
    let stop = Task { @MainActor in
      await coordinator.stop()
      await coordinator.stop()
      await events.append("stop-returned")
    }
    await cleanupGate.waitUntilEntered()
    await startGate.open()
    await reconcile.value
    let valuesBeforeCleanup = await events.values()
    XCTAssertFalse(valuesBeforeCleanup.contains("stop-returned"))
    await cleanupGate.open()
    await stop.value
    await coordinator.reconcile(demands: [demand])

    let values = await events.values()
    XCTAssertTrue(watch.wasStopped)
    XCTAssertEqual(values.filter { $0 == "remove" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "watch-returned" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "stop-returned" }.count, 1)
    XCTAssertFalse(values.contains("refresh"))
  }

  func testSubmitImmediateAfterStopIsRejected() async throws {
    let events = GitRefreshCoordinatorEventRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, _, _ in await events.append("refresh") },
      removeAllDemand: { _ in await events.append("remove") }
    )

    await coordinator.stop()
    await coordinator.submitImmediate(
      repositoryID: repositoryID,
      trigger: .manual,
      slices: [.workingTree],
      consumerReceipts: []
    )

    let values = await events.values()
    XCTAssertEqual(values, [])
  }

  func testSubmitImmediateRacingStopIsDrainedAfterSubmissionCompletes() async throws {
    let submitGate = GitRefreshCoordinatorGate()
    let events = GitRefreshCoordinatorEventRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, _, _ in
        await events.append("submit-entered")
        await submitGate.wait()
        await events.append("submit-completed")
      },
      removeAllDemand: { _ in await events.append("remove") }
    )

    let submission = Task { @MainActor in
      await coordinator.submitImmediate(
        repositoryID: repositoryID,
        trigger: .manual,
        slices: [.workingTree],
        consumerReceipts: []
      )
    }
    await submitGate.waitUntilEntered()
    let stop = Task { @MainActor in
      await coordinator.stop()
      await events.append("stop-returned")
    }
    await events.waitForCount(2)
    let beforeSubmissionCompletes = await events.values()
    XCTAssertFalse(beforeSubmissionCompletes.contains("stop-returned"))

    await submitGate.open()
    await submission.value
    await stop.value

    let values = await events.values()
    XCTAssertEqual(
      values,
      ["submit-entered", "remove", "submit-completed", "remove", "stop-returned"]
    )
  }

  func testConcurrentStopCallersJoinTheSameCleanupDrain() async throws {
    let cleanupGate = GitRefreshCoordinatorGate()
    let events = GitRefreshCoordinatorEventRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorTestWatch() },
      submit: { _, _, _ in },
      removeAllDemand: { _ in
        await events.append("remove")
        await cleanupGate.wait()
      }
    )
    await coordinator.reconcile(demands: [try sidebarDemand(repositoryID)])

    let first = Task { @MainActor in
      await coordinator.stop()
      await events.append("first-returned")
    }
    await cleanupGate.waitUntilEntered()
    let second = Task { @MainActor in
      await events.append("second-entered")
      await coordinator.stop()
      await events.append("second-returned")
    }
    await events.waitForCount(2)
    let beforeCleanup = await events.values()
    XCTAssertFalse(beforeCleanup.contains("first-returned"))
    XCTAssertFalse(beforeCleanup.contains("second-returned"))

    await cleanupGate.open()
    await first.value
    await second.value

    let values = await events.values()
    XCTAssertEqual(values.filter { $0 == "remove" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "first-returned" }.count, 1)
    XCTAssertEqual(values.filter { $0 == "second-returned" }.count, 1)
  }

  func testWatchDiagnosticsCoverLifecycleRescanFailureRestartAndDedup() async throws {
    let trace = GitRefreshCoordinatorTraceSink()
    let activities = GitRefreshCoordinatorActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue),
      recordActivity: { await activities.append($0) }
    )
    let refreshes = GitRefreshCoordinatorRefreshRecorder()
    let starts = GitRefreshCoordinatorCounter()
    let first = GitRefreshCoordinatorTestWatch()
    let second = GitRefreshCoordinatorTestWatch()
    let repositoryID = GitRepositoryID(root: "/private/secret/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.layout(repositoryID) },
      startWatching: { _ in
        await starts.increment() == 1 ? first : second
      },
      submit: { _, effect, receipts in
        await refreshes.append(effect: effect, receipts: receipts)
      },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    let demand = try sidebarDemand(repositoryID)

    await coordinator.reconcile(demands: [demand])
    first.emit(.signal(.droppedDetail))
    await refreshes.waitForCount(2)
    first.emit(.signal(.failure("raw /private/secret watcher payload")))
    first.emit(.signal(.failure("raw /private/secret watcher payload")))
    first.finish()
    await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)
    let firstActivityCount = await activities.count
    XCTAssertEqual(firstActivityCount, 1)

    await coordinator.reconcile(demands: [demand])
    second.emit(.signal(.failure("raw /private/secret watcher payload")))
    second.finish()
    await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)
    let secondActivityCount = await activities.count
    XCTAssertEqual(secondActivityCount, 2)

    let lines = trace.lines
    for name in [
      "git.watch.subscription_started",
      "git.watch.subscription_stopped",
      "git.watch.subscription_failed",
      "git.watch.event_received",
      "git.watch.rescan_requested",
    ] {
      XCTAssertTrue(lines.contains { $0.contains("\"name\":\"\(name)\"") }, name)
    }
    XCTAssertFalse(lines.joined().contains("/private/secret"))
    XCTAssertFalse(lines.joined().contains("watcher payload"))
  }

  private func waitForInvalidatedSlices(
    _ expected: Set<GitRepositoryRefreshSlice>,
    in store: GitRepositoryStore,
    repositoryID: GitRepositoryID
  ) async -> Bool {
    for _ in 0..<100 {
      if await store.model(for: repositoryID.root)?.invalidatedSlices == expected {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  private func sidebarDemand(
    _ repositoryID: GitRepositoryID,
    contextGeneration: Int = 1,
    providerGeneration: UInt64 = 1,
    sourcePaneContentID: PaneContentID = "terminal"
  ) throws -> GitRepositoryDemand {
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: sourcePaneContentID,
      resolvedContextGeneration: contextGeneration,
      terminalProviderGeneration: providerGeneration,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:tab"),
      repositoryID: repositoryID,
      source: .sidebar(receipt)
    )
  }

  private func changesDemand(
    _ repositoryID: GitRepositoryID,
    generation: Int = 0
  ) throws -> GitRepositoryDemand {
    let receipt = GitChangesPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: repositoryID,
      paneAcquisitionGeneration: generation,
      activeSourceMode: .workingTree
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("changes:changes"),
      repositoryID: repositoryID,
      source: .changesPane(receipt)
    )
  }

  nonisolated private static func layout(_ repositoryID: GitRepositoryID) throws
    -> GitRepositoryWatchLayout
  {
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

  nonisolated private static func snapshot(
    _ repositoryID: GitRepositoryID
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: "project",
      availability: GitRepositoryAvailability(state: .available)
    )
  }
}

private actor GitRefreshCoordinatorEventRecorder {
  private var events: [String] = []

  func append(_ event: String) {
    events.append(event)
  }

  func values() -> [String] {
    events
  }

  func waitForCount(_ count: Int) async {
    while events.count < count {
      await Task.yield()
    }
  }
}

private actor GitRefreshCoordinatorCounter {
  private var count = 0

  func increment() -> Int {
    count += 1
    return count
  }

  func value() -> Int {
    count
  }
}

private actor GitRefreshCoordinatorRefreshRecorder {
  private var values: [(GitRepositoryRefreshEffect, Set<GitRefreshConsumerReceipt>)] = []

  func append(
    effect: GitRepositoryRefreshEffect,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {
    values.append((effect, receipts))
  }

  func effects() -> [GitRepositoryRefreshEffect] {
    values.map(\.0)
  }

  func receiptCounts() -> [Int] {
    values.map { $0.1.count }
  }

  func waitForCount(_ count: Int) async {
    while values.count < count {
      await Task.yield()
    }
  }
}

private actor GitRefreshCoordinatorActivityRecorder {
  private var activities: [GitRefreshFailureActivity] = []

  func append(_ activity: GitRefreshFailureActivity) {
    activities.append(activity)
  }

  var count: Int {
    activities.count
  }
}

private final class GitRefreshCoordinatorTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  func enqueue(_ line: String) {
    lock.withLock { storedLines.append(line) }
  }

  var lines: [String] {
    lock.withLock { storedLines }
  }

  func records() throws -> [[String: Any]] {
    try lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }
}

private actor GitRefreshCoordinatorGate {
  private var entered = false
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    entered = true
    while !isOpen {
      await withCheckedContinuation { waiters.append($0) }
    }
  }

  func waitUntilEntered() async {
    while !entered {
      await Task.yield()
    }
  }

  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    pending.forEach { $0.resume() }
  }
}

private final class GitRefreshCoordinatorTestWatch: GitRepositoryWatchSubscription,
  @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation
  private let onStop: @Sendable () -> Void
  private let finishesOnStop: Bool
  private let lock = NSLock()
  private var stopped = false

  init(
    startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date()),
    finishesOnStop: Bool = true,
    onStop: @escaping @Sendable () -> Void = {}
  ) {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
    self.startOutcome = startOutcome
    self.finishesOnStop = finishesOnStop
    self.onStop = onStop
  }

  var wasStopped: Bool {
    lock.withLock { stopped }
  }

  func emit(_ item: GitRepositoryWatchItem) {
    continuation.yield(item)
  }

  func finish() {
    continuation.finish()
  }

  func stop() {
    lock.withLock { stopped = true }
    onStop()
    if finishesOnStop {
      continuation.finish()
    }
  }
}
