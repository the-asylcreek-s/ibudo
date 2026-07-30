import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRefreshCoalescerSwiftPMTests")
struct GitRefreshCoalescerSwiftPMTests {
  @Test
  func watcherBurstUnionsIndexAndHeadEffectsWithoutLosingHistory() async throws {
    let store = GitRepositoryStore()
    await Self.materialize(.history, in: store, repoRoot: "/repo")
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let firstReceipt = GitRefreshConsumerReceipt.changesPane(
      GitChangesPaneRefreshReceipt(
        paneContentID: PaneContentID("first"),
        capturedRepositoryID: GitRepositoryID(root: "/repo"),
        paneAcquisitionGeneration: 1,
        activeSourceMode: .workingTree
      )
    )
    let secondReceipt = GitRefreshConsumerReceipt.changesPane(
      GitChangesPaneRefreshReceipt(
        paneContentID: PaneContentID("second"),
        capturedRepositoryID: GitRepositoryID(root: "/repo"),
        paneAcquisitionGeneration: 1,
        activeSourceMode: .staged
      )
    )

    await coalescer.submit(
      repositoryID: GitRepositoryID(root: "/repo"),
      effect: GitRefreshRoutingPolicy.effect(for: .indexReplacement),
      consumerReceipts: [firstReceipt]
    )
    await coalescer.submit(
      repositoryID: GitRepositoryID(root: "/repo"),
      effect: GitRefreshRoutingPolicy.effect(for: .headReplacement),
      consumerReceipts: [secondReceipt]
    )
    await scheduler.advance()
    await acquisitions.waitForCount(1)
    let request = try #require(await acquisitions.request(at: 0))

    #expect(request.requestedSlices == [.branch, .workingTree, .history])
    #expect(request.effect.invalidatedSlices == [.history])
    #expect(request.effect.invalidatesActiveDiffs)
    #expect(request.effect.eventCount == 2)
    #expect(request.effect.triggers == [.watcher])
    #expect(request.consumerReceipts == [firstReceipt, secondReceipt])
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: GitRepositoryID(root: "/repo"))
  }

  @Test
  func manualRequestPromotesScheduledWatcherWithoutFreshDebounce() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed))
    )
    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.manual))
    await acquisitions.waitForCount(1)
    let request = try #require(await acquisitions.request(at: 0))
    #expect(request.effect.triggers == [.watcher, .manual])

    await scheduler.advance()
    #expect(await acquisitions.count == 1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)
  }

  @Test
  func eventsDuringRunProduceOneImmediateTrailingUnion() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .indexReplacement)
    )
    await scheduler.advance()
    await acquisitions.waitForCount(1)
    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .headReplacement)
    )
    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.mutation))
    #expect(await acquisitions.count == 1)

    await acquisitions.complete(at: 0)
    await acquisitions.waitForCount(2)
    let trailing = try #require(await acquisitions.request(at: 1))
    #expect(trailing.effect.triggers == [.watcher, .mutation])
    #expect(trailing.effect.eventCount == 1)
    #expect(trailing.effect.requestCount == 1)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)
  }

  @Test
  func newerOwnershipGenerationSupersedesScheduledWork() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let watcher = try GitCoordinatedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: repositoryID, generation: 1),
      trigger: .watcher,
      requestedSlices: [.history],
      invalidatesActiveDiffs: false,
      operationID: nil,
      consumerReceipts: [],
      createdAt: Date(timeIntervalSince1970: 1)
    )
    let manual = try GitCoordinatedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: repositoryID, generation: 2),
      trigger: .manual,
      requestedSlices: [.workingTree],
      invalidatesActiveDiffs: true,
      operationID: nil,
      consumerReceipts: [],
      createdAt: Date(timeIntervalSince1970: 2)
    )

    await coalescer.submit(request: watcher, routedEffect: .none)
    await coalescer.submit(request: manual, routedEffect: .none)
    await acquisitions.waitForCount(1)
    let request = try #require(await acquisitions.request(at: 0))
    #expect(request.requestedSlices == [.workingTree])
    #expect(request.effect.triggers == [.manual])
    await scheduler.advance()
    #expect(await acquisitions.count == 1)
    await acquisitions.complete(at: 0)
  }

  @Test
  func newerOwnershipGenerationWaitsForCancellationInsensitiveAcquisition() async throws {
    let acquisitions = ControlledGitRefreshAcquisitions()
    let completions = GitRefreshCompletionRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      acquire: acquisitions.acquire,
      didComplete: { await completions.record($0) }
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let first = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 1, trigger: .manual)
    let replacement = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 2, trigger: .manual)

    await coalescer.submit(request: first, routedEffect: .none)
    await acquisitions.waitForCount(1)
    await coalescer.submit(request: replacement, routedEffect: .none)
    #expect(await acquisitions.count == 1)
    #expect(await acquisitions.maximumActiveCount == 1)

    await acquisitions.complete(at: 0)
    await acquisitions.waitForCount(2)
    #expect(await acquisitions.maximumActiveCount == 1)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)
    #expect(await completions.count == 1)
  }

  @Test
  func removalSuppressesLateAcceptanceAndDrainWaitsForAcquisitionTermination() async {
    let runner = CancellationInsensitiveGitRunner()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)
    let completions = GitRefreshCompletionRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: { await service.refresh(request: $0) },
      didComplete: { await completions.record($0) }
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.manual))
    await runner.waitForRequestCount(1)

    await coalescer.removeAllDemand(repositoryID: repositoryID)
    let drainProbe = GitRefreshDrainProbe()
    let drain = Task {
      await drainProbe.recordStarted()
      await coalescer.drain(repositoryID: repositoryID)
      await drainProbe.recordCompleted()
    }
    await drainProbe.waitUntilStarted()
    #expect(await drainProbe.completed == false)

    await runner.complete(at: 0)
    await drain.value
    #expect(await store.model(for: "/repo")?.workingTreeRefresh.hasSuccessfulValue == false)
    #expect(await completions.count == 0)
  }

  @Test
  func disjointReplacementCannotAcceptCancellationInsensitiveOldSlice() async throws {
    let runner = CancellationInsensitiveGitRunner()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: { await service.refresh(request: $0) }
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let workingTree = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 1,
      trigger: .manual,
      slices: [.workingTree]
    )
    let history = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 2,
      trigger: .manual,
      slices: [.history]
    )

    await coalescer.submit(request: workingTree, routedEffect: .none)
    await runner.waitForRequestCount(1)
    await coalescer.submit(request: history, routedEffect: .none)
    await runner.complete(at: 0)
    await runner.waitForRequestCount(2)
    await runner.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)

    let model = try #require(await store.model(for: "/repo"))
    #expect(model.workingTreeRefresh.hasSuccessfulValue == false)
    #expect(model.historyRefresh.hasSuccessfulValue)
  }

  @Test
  func contextRequestRunsImmediatelyWithoutAdvancingWatcherScheduler() async {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire
    )

    await coalescer.submit(
      repositoryID: GitRepositoryID(root: "/repo"),
      effect: Self.immediateEffect(.context)
    )
    await acquisitions.waitForCount(1)
    #expect(await acquisitions.count == 1)
    await acquisitions.complete(at: 0)
  }

  @Test
  func replacementDuringMaterializationPreventsOldAcquisitionFromStarting() async throws {
    let materialization = ControlledGitMaterializedSlices()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      materializedSlices: materialization.load,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let old = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 1, trigger: .manual)
    let replacement = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 2, trigger: .manual)

    await coalescer.submit(request: old, routedEffect: .none)
    await materialization.waitForRequestCount(1)
    await coalescer.submit(request: replacement, routedEffect: .none)
    #expect(await acquisitions.count == 0)

    await materialization.complete(at: 0)
    await materialization.waitForRequestCount(2)
    #expect(await acquisitions.count == 0)
    await materialization.complete(at: 1)
    await acquisitions.waitForCount(1)
    #expect(await acquisitions.maximumActiveCount == 1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)
  }

  @Test
  func removalDuringMaterializationCancelsBeforeAcquisitionAndDrainWaits() async {
    let materialization = ControlledGitMaterializedSlices()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let store = GitRepositoryStore()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      materializedSlices: materialization.load,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")

    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.manual))
    await materialization.waitForRequestCount(1)
    await coalescer.removeAllDemand(repositoryID: repositoryID)
    let drainProbe = GitRefreshDrainProbe()
    let drain = Task {
      await drainProbe.recordStarted()
      await coalescer.drain(repositoryID: repositoryID)
      await drainProbe.recordCompleted()
    }
    await drainProbe.waitUntilStarted()
    #expect(await drainProbe.completed == false)
    #expect(await acquisitions.count == 0)

    await materialization.complete(at: 0)
    await drain.value
    #expect(await acquisitions.count == 0)
    #expect(await store.model(for: "/repo") == nil)
  }

  @Test
  func removedSubmissionCannotResumeAfterInvalidationAndRestartWork() async {
    let invalidation = ControlledFirstGitInvalidation()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let store = GitRepositoryStore()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      scheduler: scheduler,
      invalidate: { slices, repositoryID in
        await store.invalidate(slices: slices, repoRoot: repositoryID.root)
        await invalidation.run()
      },
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let submission = Task {
      await coalescer.submit(
        repositoryID: repositoryID,
        effect: GitRefreshRoutingPolicy.effect(for: .headReplacement)
      )
    }
    await invalidation.waitForFirstRequest()

    await coalescer.removeAllDemand(repositoryID: repositoryID)
    await invalidation.completeFirst()
    await submission.value
    await scheduler.advance()

    #expect(await acquisitions.count == 0)
    #expect(await store.model(for: "/repo")?.invalidatedSlices == [.history])
  }

  @Test
  func olderSubmissionCannotContaminateNewGenerationAfterInvalidationResumes() async throws {
    let invalidation = ControlledFirstGitInvalidation()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let store = GitRepositoryStore()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      invalidate: { slices, repositoryID in
        await store.invalidate(slices: slices, repoRoot: repositoryID.root)
        await invalidation.run()
      },
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let old = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 1, trigger: .watcher)
    let replacement = try Self.coordinatedRequest(
      repositoryID: repositoryID, generation: 2, trigger: .manual)
    let oldSubmission = Task {
      await coalescer.submit(
        request: old,
        routedEffect: GitRefreshRoutingPolicy.effect(for: .headReplacement)
      )
    }
    await invalidation.waitForFirstRequest()

    await coalescer.submit(request: replacement, routedEffect: .none)
    await acquisitions.waitForCount(1)
    await invalidation.completeFirst()
    await oldSubmission.value
    let request = try #require(await acquisitions.request(at: 0))

    #expect(request.effect.triggers == [.manual])
    #expect(request.effect.invalidatedSlices.isEmpty)
    #expect(await store.model(for: "/repo")?.invalidatedSlices == [.history])
    await acquisitions.complete(at: 0)
  }

  @Test
  func removalBetweenAuthorizationAndAcquireEntryPreventsReadStart() async {
    let beforeAcquisition = ControlledGitAsyncGate()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      beforeAcquisition: { _ in await beforeAcquisition.wait() },
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.manual))
    await beforeAcquisition.waitUntilEntered()

    await coalescer.removeAllDemand(repositoryID: repositoryID)
    let drain = Task { await coalescer.drain(repositoryID: repositoryID) }
    await beforeAcquisition.release()
    await drain.value

    #expect(await acquisitions.count == 0)
  }

  @Test
  func drainWaitsForCompletionCallback() async {
    let completion = ControlledGitAsyncGate()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      acquire: acquisitions.acquire,
      didComplete: { _ in await completion.wait() }
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    await coalescer.submit(repositoryID: repositoryID, effect: Self.immediateEffect(.manual))
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await completion.waitUntilEntered()

    let probe = GitRefreshDrainProbe()
    let drain = Task {
      await probe.recordStarted()
      await coalescer.drain(repositoryID: repositoryID)
      await probe.recordCompleted()
    }
    await probe.waitUntilStarted()
    #expect(await probe.completed == false)

    await completion.release()
    await drain.value
    #expect(await probe.completed)
  }

  @Test
  func differentRepositoriesAcquireConcurrentlyAndRemovalCancelsPublication() async {
    let acquisitions = ControlledGitRefreshAcquisitions()
    let completions = GitRefreshCompletionRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      acquire: acquisitions.acquire,
      didComplete: { await completions.record($0) }
    )
    let first = GitRepositoryID(root: "/repo-a")
    let second = GitRepositoryID(root: "/repo-b")

    await coalescer.submit(repositoryID: first, effect: Self.immediateEffect(.manual))
    await coalescer.submit(repositoryID: second, effect: Self.immediateEffect(.manual))
    await acquisitions.waitForCount(2)
    await coalescer.removeAllDemand(repositoryID: first)
    await acquisitions.complete(at: 0)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: second)

    #expect(await completions.repositoryIDs == [second])
  }

  @Test
  func invalidationSurvivesDemandRemovalAndFreshnessExpirySubmitsNothing() async {
    let store = GitRepositoryStore(staleAfter: 0)
    let acquisitions = ControlledGitRefreshAcquisitions()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: acquisitions.acquire
    )
    let repositoryID = GitRepositoryID(root: "/repo")

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .stashRefChanged)
    )
    await coalescer.removeAllDemand(repositoryID: repositoryID)
    for _ in 0..<20 { await Task.yield() }

    #expect(await store.model(for: "/repo")?.invalidatedSlices == [.stash])
    #expect(await acquisitions.count == 0)
  }

  @Test
  func lifecycleReportsExactScheduledAndRunningCancellationReasons() async {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire,
      lifecycle: { await lifecycle.record($0) }
    )
    let scheduledRepository = GitRepositoryID(root: "/scheduled")
    await coalescer.submit(
      repositoryID: scheduledRepository,
      effect: GitRefreshRoutingPolicy.effect(for: .headReplacement)
    )
    await coalescer.removeAllDemand(repositoryID: scheduledRepository)
    await scheduler.advance()

    let runningRepository = GitRepositoryID(root: "/running")
    await coalescer.submit(
      repositoryID: runningRepository,
      effect: Self.immediateEffect(.manual)
    )
    await acquisitions.waitForCount(1)
    await coalescer.removeAllDemand(repositoryID: runningRepository)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: runningRepository)

    #expect(
      await lifecycle.phases(for: scheduledRepository)
        == [.requested, .cancelled]
    )
    #expect(
      await lifecycle.reasons(for: scheduledRepository)
        == ["scheduled_demand_removed"]
    )
    #expect(
      await lifecycle.phases(for: runningRepository)
        == [.requested, .started, .cancelled]
    )
    #expect(
      await lifecycle.reasons(for: runningRepository)
        == ["running_demand_removed"]
    )
  }

  @Test
  func lifecycleReportsCoalescedCountBeforeOneStartedAcquisition() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire,
      lifecycle: { await lifecycle.record($0) }
    )
    let repositoryID = GitRepositoryID(root: "/repo")

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .indexReplacement)
    )
    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .headReplacement)
    )
    await scheduler.advance()
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)

    #expect(
      await lifecycle.phases(for: repositoryID) == [
        .requested, .requested, .coalesced, .started, .completed,
      ])
    #expect(await lifecycle.coalescedCounts(for: repositoryID) == [2])
  }

  @Test
  func terminalClassificationPrecedesFailureAndSuccessSideEffects() async throws {
    let store = GitRepositoryStore()
    await Self.materialize(.workingTree, in: store, repoRoot: "/repo")
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let repositoryID = GitRepositoryID(root: "/repo")
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: acquisitions.acquire,
      lifecycle: { await lifecycle.record($0) },
      classifyTerminal: {
        GitRefreshTerminalReceiptPartition(
          currentReceipts: [],
          staleReceipts: $0.request.consumerReceipts
        )
      }
    )
    let effect = GitRefreshRoutingPolicy.effect(
      for: [.status],
      operationID: GitOperationID("stage-operation"),
      operationFamily: .stage
    )
    let receipt = GitRefreshConsumerReceipt.changesPane(
      GitChangesPaneRefreshReceipt(
        paneContentID: "changes",
        capturedRepositoryID: repositoryID,
        paneAcquisitionGeneration: 1,
        activeSourceMode: .workingTree
      )
    )

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: effect,
      consumerReceipts: [receipt]
    )
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)

    let terminal = try #require(await lifecycle.terminal(for: repositoryID))
    #expect(terminal.phase == .staleDiscarded)
    #expect(terminal.reason == "consumer_receipts_invalidated")
    #expect(terminal.cacheHit == true)
    #expect(terminal.operationFamily == .stage)
  }

  @Test
  func mixedTerminalReceiptsEmitStaleEvidenceAndPublishOnlyCurrentReceipts() async throws {
    let store = GitRepositoryStore()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let completions = GitRefreshCompletionRecorder()
    let repositoryID = GitRepositoryID(root: "/repo")
    let currentReceipt = GitRefreshConsumerReceipt.changesPane(
      GitChangesPaneRefreshReceipt(
        paneContentID: "changes",
        capturedRepositoryID: repositoryID,
        paneAcquisitionGeneration: 1,
        activeSourceMode: .workingTree
      )
    )
    let staleReceipt = GitRefreshConsumerReceipt.changesPane(
      GitChangesPaneRefreshReceipt(
        paneContentID: "stale-changes",
        capturedRepositoryID: repositoryID,
        paneAcquisitionGeneration: 1,
        activeSourceMode: .workingTree
      )
    )
    let coalescer = GitRefreshCoalescer(
      repositoryStore: store,
      acquire: acquisitions.acquire,
      didComplete: { await completions.record($0) },
      lifecycle: { await lifecycle.record($0) },
      classifyTerminal: { _ in
        GitRefreshTerminalReceiptPartition(
          currentReceipts: [currentReceipt],
          staleReceipts: [staleReceipt]
        )
      }
    )

    await coalescer.submit(
      repositoryID: repositoryID,
      effect: GitRefreshRoutingPolicy.effect(for: .indexReplacement),
      consumerReceipts: [currentReceipt, staleReceipt]
    )
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)

    let terminals = await lifecycle.terminals(for: repositoryID)
    #expect(terminals.map(\.phase) == [.staleDiscarded, .completed])
    #expect(terminals[0].consumerReceipts == [staleReceipt])
    #expect(terminals[1].consumerReceipts == [currentReceipt])
    #expect(await completions.receipts == [[currentReceipt]])
  }

  @Test
  func scheduledOwnershipReplacementCancelsWithoutFalseCoalescing() async throws {
    let scheduler = ManualGitRefreshCoalescerScheduler()
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      scheduler: scheduler,
      acquire: acquisitions.acquire,
      lifecycle: { await lifecycle.record($0) }
    )
    let repositoryID = GitRepositoryID(root: "/scheduled-replacement")
    let first = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 1,
      trigger: .watcher
    )
    let replacement = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 2,
      trigger: .manual
    )

    await coalescer.submit(request: first, routedEffect: .none)
    await coalescer.submit(request: replacement, routedEffect: .none)
    await acquisitions.waitForCount(1)
    await acquisitions.complete(at: 0)
    await coalescer.drain(repositoryID: repositoryID)

    #expect(
      await lifecycle.phases(for: repositoryID) == [
        .requested, .cancelled, .requested, .started, .completed,
      ])
    #expect(await lifecycle.coalescedCounts(for: repositoryID).isEmpty)
  }

  @Test
  func runningOwnershipReplacementCancelsWithoutFalseCoalescing() async throws {
    let acquisitions = ControlledGitRefreshAcquisitions()
    let lifecycle = GitRefreshLifecycleRecorder()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: GitRepositoryStore(),
      acquire: acquisitions.acquire,
      lifecycle: { await lifecycle.record($0) }
    )
    let repositoryID = GitRepositoryID(root: "/running-replacement")
    let first = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 1,
      trigger: .manual
    )
    let replacement = try Self.coordinatedRequest(
      repositoryID: repositoryID,
      generation: 2,
      trigger: .manual
    )

    await coalescer.submit(request: first, routedEffect: .none)
    await acquisitions.waitForCount(1)
    await coalescer.submit(request: replacement, routedEffect: .none)
    await acquisitions.complete(at: 0)
    await acquisitions.waitForCount(2)
    await acquisitions.complete(at: 1)
    await coalescer.drain(repositoryID: repositoryID)

    #expect(
      await lifecycle.phases(for: repositoryID) == [
        .requested, .started, .cancelled, .requested, .started, .completed,
      ])
    #expect(await lifecycle.coalescedCounts(for: repositoryID).isEmpty)
  }

  private static func immediateEffect(
    _ trigger: GitRepositoryRefreshTrigger
  ) -> GitRepositoryRefreshEffect {
    GitRepositoryRefreshEffect(
      repositorySlices: [.workingTree],
      operationIDs: trigger == .mutation ? [GitOperationID("mutation")] : [],
      triggers: [trigger],
      requestCount: 1
    )
  }

  private static func materialize(
    _ slice: GitRepositoryRefreshSlice,
    in store: GitRepositoryStore,
    repoRoot: String
  ) async {
    let request = await store.beginRefresh(repoRoot: repoRoot, slices: [slice])
    _ = await store.completeRefresh(
      request: request,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: repoRoot),
          displayName: "repo",
          availability: GitRepositoryAvailability(state: .available)
        )
      ),
      slices: [slice]
    )
  }

  private static func coordinatedRequest(
    repositoryID: GitRepositoryID,
    generation: Int,
    trigger: GitRepositoryRefreshTrigger,
    slices: Set<GitRepositoryRefreshSlice> = [.workingTree]
  ) throws -> GitCoordinatedRefreshRequest {
    try GitCoordinatedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: repositoryID, generation: generation),
      trigger: trigger,
      requestedSlices: slices,
      invalidatesActiveDiffs: false,
      operationID: nil,
      consumerReceipts: [],
      createdAt: Date(timeIntervalSince1970: TimeInterval(generation))
    )
  }
}

private actor ControlledGitRefreshAcquisitions {
  private var requests: [GitCoalescedRefreshRequest] = []
  private var continuations: [CheckedContinuation<GitRepositoryRefreshOutcome?, Never>?] = []
  private var activeCount = 0
  private(set) var maximumActiveCount = 0

  var count: Int { requests.count }

  func acquire(_ request: GitCoalescedRefreshRequest) async -> GitRepositoryRefreshOutcome? {
    requests.append(request)
    activeCount += 1
    maximumActiveCount = max(maximumActiveCount, activeCount)
    let outcome = await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
    activeCount -= 1
    return outcome
  }

  func waitForCount(_ expected: Int) async {
    while requests.count < expected { await Task.yield() }
  }

  func request(at index: Int) -> GitCoalescedRefreshRequest? {
    requests.indices.contains(index) ? requests[index] : nil
  }

  func complete(at index: Int) {
    continuations[index]?.resume(returning: nil)
    continuations[index] = nil
  }
}

private actor GitRefreshCompletionRecorder {
  private(set) var repositoryIDs: [GitRepositoryID] = []
  private(set) var receipts: [Set<GitRefreshConsumerReceipt>] = []
  var count: Int { repositoryIDs.count }

  func record(_ result: GitCoalescedRefreshResult) {
    repositoryIDs.append(result.request.acquisition.repositoryID)
    receipts.append(result.request.consumerReceipts)
  }
}

private actor GitRefreshLifecycleRecorder {
  private var diagnostics: [GitRefreshDiagnostic] = []

  func record(_ diagnostic: GitRefreshDiagnostic) {
    diagnostics.append(diagnostic)
  }

  func phases(for repositoryID: GitRepositoryID) -> [GitRefreshDiagnosticPhase] {
    diagnostics.filter { $0.repositoryID == repositoryID }.map(\.phase)
  }

  func reasons(for repositoryID: GitRepositoryID) -> [String] {
    diagnostics.filter { $0.repositoryID == repositoryID }.compactMap(\.reason)
  }

  func coalescedCounts(for repositoryID: GitRepositoryID) -> [Int] {
    diagnostics.filter {
      $0.repositoryID == repositoryID && $0.phase == .coalesced
    }.compactMap(\.coalescedCount)
  }

  func terminal(for repositoryID: GitRepositoryID) -> GitRefreshDiagnostic? {
    diagnostics.last {
      $0.repositoryID == repositoryID
        && [.completed, .failed, .cancelled, .staleDiscarded].contains($0.phase)
    }
  }

  func terminals(for repositoryID: GitRepositoryID) -> [GitRefreshDiagnostic] {
    diagnostics.filter {
      $0.repositoryID == repositoryID
        && [.completed, .failed, .cancelled, .staleDiscarded].contains($0.phase)
    }
  }
}

private actor CancellationInsensitiveGitRunner: GitCommandRunning {
  private var continuations: [CheckedContinuation<GitCommandResult, Never>?] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while continuations.count < count { await Task.yield() }
  }

  func complete(at index: Int) {
    continuations[index]?.resume(returning: .succeeded(stdout: Data(), stderr: Data()))
    continuations[index] = nil
  }
}

private actor GitRefreshDrainProbe {
  private(set) var started = false
  private(set) var completed = false

  func recordStarted() {
    started = true
  }

  func recordCompleted() {
    completed = true
  }

  func waitUntilStarted() async {
    while started == false { await Task.yield() }
  }
}

private actor ControlledGitMaterializedSlices {
  private var continuations: [CheckedContinuation<Set<GitRepositoryRefreshSlice>, Never>?] = []

  func load(_ repositoryID: GitRepositoryID) async -> Set<GitRepositoryRefreshSlice> {
    await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while continuations.count < count { await Task.yield() }
  }

  func complete(
    at index: Int,
    slices: Set<GitRepositoryRefreshSlice> = []
  ) {
    continuations[index]?.resume(returning: slices)
    continuations[index] = nil
  }
}

private actor ControlledFirstGitInvalidation {
  private var requestCount = 0
  private var continuation: CheckedContinuation<Void, Never>?

  func run() async {
    requestCount += 1
    guard requestCount == 1 else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  func waitForFirstRequest() async {
    while continuation == nil { await Task.yield() }
  }

  func completeFirst() {
    continuation?.resume()
    continuation = nil
  }
}

private actor ControlledGitAsyncGate {
  private var entered = false
  private var continuation: CheckedContinuation<Void, Never>?

  func wait() async {
    entered = true
    await withCheckedContinuation { continuation in
      self.continuation = continuation
    }
  }

  func waitUntilEntered() async {
    while entered == false { await Task.yield() }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}
