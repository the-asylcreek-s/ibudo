import Foundation
import IbudoCore
import Testing

@Suite("GitRefreshRoutingPolicySwiftPMTests")
struct GitRefreshRoutingPolicySwiftPMTests {
  private typealias WatcherRow = (
    signal: GitRepositoryWatchSignal,
    eager: Set<GitRepositoryRefreshSlice>,
    materialized: Set<GitRepositoryRefreshSlice>,
    activeDiffs: Bool
  )

  private typealias MutationRow = (
    domains: Set<GitOperationRefreshDomain>,
    eager: Set<GitRepositoryRefreshSlice>,
    materialized: Set<GitRepositoryRefreshSlice>,
    activeDiffs: Bool
  )

  @Test
  func watcherRoutingCoversEveryEventRow() {
    let rows: [WatcherRow] = [
      (.worktreeContent(.created), [.workingTree], [], true),
      (.worktreeContent(.changed), [.workingTree], [], true),
      (.worktreeContent(.removed), [.workingTree], [], true),
      (.worktreeContent(.renamed), [.workingTree], [], true),
      (.indexReplacement, [.workingTree], [], true),
      (.headReplacement, [.branch, .workingTree], [.history], true),
      (.refsChanged, [.branch, .workingTree], [.history], true),
      (.packedRefsChanged, [.branch, .workingTree], [.history, .stash], true),
      (.configChanged, [.branch, .workingTree], [], true),
      (.stashRefChanged, [], [.stash], false),
      (.rootChanged, [.branch, .workingTree], [.history, .stash], true),
      (.droppedDetail, [.branch, .workingTree], [.history, .stash], true),
      (.unknown, [.branch, .workingTree], [.history, .stash], true),
      (.unclassifiable, [.branch, .workingTree], [.history, .stash], true),
    ]

    for (signal, eager, materialized, activeDiffs) in rows {
      let effect = GitRefreshRoutingPolicy.effect(for: signal)
      #expect(effect.repositorySlices == eager)
      #expect(effect.materializedSliceCandidates == materialized)
      #expect(effect.invalidatedSlices == materialized)
      #expect(effect.invalidatesActiveDiffs == activeDiffs)
      #expect(effect.eventCount == 1)
      #expect(effect.requestCount == 0)
      #expect(effect.triggers == [.watcher])
    }
  }

  @Test
  func watcherPathsScopeOnlyAWatcherOnlyEffect() {
    let scoped = GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed, paths: .paths(["a"])))
    #expect(scoped.diffContentPaths == .paths(["a"]))
    let other = GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed, paths: .paths(["b"])))
    #expect(scoped.union(other).diffContentPaths == .paths(["a", "b"]))
    // An unscoped event and an index replacement cannot name their files.
    #expect(GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed)).diffContentPaths == .all)
    #expect(scoped.union(GitRefreshRoutingPolicy.effect(for: .indexReplacement)).diffContentPaths == .all)
    #expect(scoped.union(GitRefreshRoutingPolicy.effect(for: .headReplacement)).diffContentPaths == .all)
    // A stash change refreshes no working tree files, so it leaves the scope alone.
    #expect(scoped.union(GitRefreshRoutingPolicy.effect(for: .stashRefChanged)).diffContentPaths == .paths(["a"]))
  }

  @Test
  func everyRefreshThatIsNotAWatcherOnlyEventReadsEveryFile() {
    let poll = GitRepositoryRefreshEffect(
      repositorySlices: [.workingTree], triggers: [.watcher], requestCount: 1)
    #expect(poll.diffContentPaths == .all)
    let scoped = GitRefreshRoutingPolicy.effect(for: .worktreeContent(.changed, paths: .paths(["a"])))
    let withContext = scoped.union(
      GitRepositoryRefreshEffect(repositorySlices: [.workingTree], triggers: [.context]))
    #expect(withContext.diffContentPaths == .all)
    #expect(scoped.union(GitRefreshRoutingPolicy.manualFullRefreshEffect()).diffContentPaths == .all)
  }

  @Test
  func lifecycleSignalsDoNotScheduleRepositoryReads() {
    for signal in [GitRepositoryWatchSignal.streamFinished, .failure("watch_failed")] {
      #expect(GitRefreshRoutingPolicy.effect(for: signal) == .none)
    }
  }

  @Test
  func materializedHistoryAndStashAreLazyUntilPresented() {
    let head = GitRefreshRoutingPolicy.effect(for: .headReplacement)
    let packedRefs = GitRefreshRoutingPolicy.effect(for: .packedRefsChanged)
    let stash = GitRefreshRoutingPolicy.effect(for: .stashRefChanged)

    #expect(head.requestedSlices(materializedSlices: []) == [.branch, .workingTree])
    #expect(
      head.requestedSlices(materializedSlices: [.history]) == [.branch, .workingTree, .history])
    #expect(packedRefs.requestedSlices(materializedSlices: []) == [.branch, .workingTree])
    #expect(
      packedRefs.requestedSlices(materializedSlices: [.history, .stash])
        == [.branch, .workingTree, .history, .stash]
    )
    #expect(stash.requestedSlices(materializedSlices: []) == [])
    #expect(stash.requestedSlices(materializedSlices: [.stash]) == [.stash])
  }

  @Test
  func refreshEffectsUnionDomainsIdentitiesAndCounts() {
    let operation = GitOperationID("operation")
    let combined =
      GitRefreshRoutingPolicy.effect(for: .headReplacement)
      .union(
        GitRefreshRoutingPolicy.effect(
          for: [.stash, .status],
          operationID: operation
        )
      )
      .union(GitRefreshRoutingPolicy.effect(for: .droppedDetail))

    #expect(combined.repositorySlices == [.branch, .workingTree])
    #expect(combined.materializedSliceCandidates == [.history, .stash])
    #expect(combined.invalidatedSlices == [.history, .stash])
    #expect(combined.invalidatesActiveDiffs)
    #expect(combined.operationIDs == [operation])
    #expect(combined.triggers == [.watcher, .mutation])
    #expect(combined.eventCount == 2)
    #expect(combined.requestCount == 1)
  }

  @Test
  func mutationDomainsMapWithoutViewOwnedPolicy() {
    let operation = GitOperationID("operation")
    let rows: [MutationRow] = [
      ([.status], [.workingTree], [], true),
      ([.branch], [.branch, .workingTree], [.history], true),
      ([.cache], [.branch, .workingTree], [.history, .stash], true),
      ([.history], [], [.history], false),
      ([.stash], [], [.stash], false),
      (
        [.branch, .status, .history, .stash, .cache], [.branch, .workingTree],
        [.history, .stash], true
      ),
    ]

    for (domains, eager, materialized, activeDiffs) in rows {
      let effect = GitRefreshRoutingPolicy.effect(for: domains, operationID: operation)
      #expect(effect.repositorySlices == eager)
      #expect(effect.materializedSliceCandidates == materialized)
      #expect(effect.invalidatesActiveDiffs == activeDiffs)
      #expect(effect.operationIDs == [operation])
      #expect(effect.requestCount == 1)
      #expect(effect.eventCount == 0)
    }
  }

  @Test
  func manualFullRefreshIncludesBranchAndAllDependentEffects() {
    let effect = GitRefreshRoutingPolicy.manualFullRefreshEffect()

    #expect(effect.repositorySlices == [.branch, .workingTree])
    #expect(effect.materializedSliceCandidates == [.history, .stash])
    #expect(effect.invalidatedSlices == [.history, .stash])
    #expect(effect.invalidatesActiveDiffs)
    #expect(effect.triggers == [.manual])
    #expect(effect.requestCount == 1)
  }

  @Test
  func coordinatedRequestKeepsAcquisitionSeparateFromPublicationReceipts() throws {
    let sidebar = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: "source",
      resolvedContextGeneration: 2,
      terminalProviderGeneration: 3,
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      repoRoot: "/tmp/project"
    )
    let changes = GitDiffPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: GitRepositoryID(root: "/tmp/project"),
      paneAcquisitionGeneration: 4,
      capturedSource: .uncommitted
    )
    let request = try GitCoordinatedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: GitRepositoryID(root: "/tmp/project"),
        generation: 5
      ),
      trigger: .manual,
      requestedSlices: [.workingTree],
      invalidatesActiveDiffs: true,
      operationID: nil,
      consumerReceipts: [.sidebar(sidebar), .diffPane(changes)],
      createdAt: Date(timeIntervalSince1970: 10)
    )

    #expect(request.acquisition.generation == 5)
    #expect(request.consumerReceipts.count == 2)
    #expect(request.consumerReceipts.contains(.sidebar(sidebar)))
    #expect(request.consumerReceipts.contains(.diffPane(changes)))
  }

  @Test
  func mutationRequestRequiresAnOperationID() {
    #expect(throws: GitRepositoryWatchContractError.missingMutationOperationID) {
      try makeRequest(trigger: .mutation, operationID: nil)
    }
  }

  @Test
  func nonMutationRequestRejectsAnOperationID() {
    #expect(throws: GitRepositoryWatchContractError.unexpectedOperationID) {
      try makeRequest(trigger: .manual, operationID: GitOperationID("operation"))
    }
  }

  @Test
  func requestRejectsConsumerReceiptsForAnotherRepository() {
    let receipt = GitDiffPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: GitRepositoryID(root: "/tmp/other"),
      paneAcquisitionGeneration: 1,
      capturedSource: .uncommitted
    )

    #expect(throws: GitRepositoryWatchContractError.repositoryMismatch) {
      try makeRequest(
        trigger: .manual,
        operationID: nil,
        consumerReceipts: [.diffPane(receipt)]
      )
    }
  }

  private func makeRequest(
    trigger: GitRepositoryRefreshTrigger,
    operationID: GitOperationID?,
    consumerReceipts: Set<GitRefreshConsumerReceipt> = []
  ) throws -> GitCoordinatedRefreshRequest {
    try GitCoordinatedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: GitRepositoryID(root: "/tmp/project"),
        generation: 1
      ),
      trigger: trigger,
      requestedSlices: [.workingTree],
      invalidatesActiveDiffs: true,
      operationID: operationID,
      consumerReceipts: consumerReceipts,
      createdAt: Date(timeIntervalSince1970: 10)
    )
  }
}
