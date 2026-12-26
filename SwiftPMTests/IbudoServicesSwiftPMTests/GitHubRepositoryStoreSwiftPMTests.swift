import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubRepositoryStoreSwiftPMTests")
struct GitHubRepositoryStoreSwiftPMTests {
  @Test
  func currentAndFilteredListsRetainIndependentLastKnownGoodState() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    await store.selectFilter(.closed, for: binding.localRepositoryID)
    let currentQuery = try currentQuery(repository: binding.repositoryID, generation: 1)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .closed, generation: 1)
    let metadata = try #require(await store.beginMetadataRead(binding: binding))
    let current = try #require(await store.beginCurrentRead(binding: binding, query: currentQuery))
    let list = try #require(await store.beginListRead(binding: binding, query: listQuery))
    #expect(
      try await store.acceptMetadata(
        GitHubRepositoryMetadata(
          repositoryID: binding.repositoryID,
          url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main"),
        for: metadata, source: .runtime))
    #expect(
      try await store.acceptCurrent(
        summary(1, repository: binding.repositoryID), for: current, source: .runtime))
    #expect(await store.acceptList([], for: list, source: .runtime))

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.metadata.value?.defaultBranch == "main")
    #expect(model?.current.value??.id.number == 1)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .closed)]?.value == [])
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .open)] == nil)
  }

  @Test
  func failureRetainsAcceptedValueAndEmptySuccessIsAuthoritative() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    let first = try #require(await store.beginListRead(binding: binding, query: query))
    #expect(
      try await store.acceptList(
        [summary(1, repository: binding.repositoryID)], for: first, source: .runtime))
    let failed = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 2)))
    await store.failList(.timeout, for: failed)
    #expect(
      await store.model(for: binding.localRepositoryID)?
        .lists[GitHubPullRequestListSelection(filter: .open)]?.value?.count == 1)
    let empty = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 3)))
    #expect(await store.acceptList([], for: empty, source: .runtime))
    #expect(
      await store.model(for: binding.localRepositoryID)?
        .lists[GitHubPullRequestListSelection(filter: .open)]?.value == [])
  }

  @Test
  func noPublishedHeadAcceptsNoCurrentWithoutStartingAQuery() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)

    await store.acceptNoCurrent(binding: binding)

    let current = try #require(await store.model(for: binding.localRepositoryID)?.current)
    #expect(current.refreshState == .accepted)
    #expect(current.value != nil)
    #expect(current.value! == nil)
    #expect(current.source == .runtime)
  }

  @Test
  func repositoryAndBranchABAResultsAreRejected() async throws {
    let store = GitHubRepositoryStore()
    let a = try binding(repository: "base/a", generation: 1)
    await store.bind(a)
    let oldList = try #require(
      await store.beginListRead(
        binding: a,
        query: try GitHubPullRequestListQuery(
          repositoryID: a.repositoryID, filter: .open, generation: 1)))
    let oldCurrent = try #require(
      await store.beginCurrentRead(
        binding: a, query: try currentQuery(repository: a.repositoryID, generation: 1, head: "a")))
    let b = try binding(repository: "base/b", generation: 2)
    await store.bind(b)
    let returnedA = try binding(repository: "base/a", generation: 3)
    await store.bind(returnedA)

    #expect(await store.acceptList([], for: oldList, source: .runtime) == false)
    #expect(await store.acceptCurrent(nil, for: oldCurrent, source: .runtime) == false)
  }

  @Test
  func localHeadInvalidationKeepsCurrentForDisplayOnly() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    try await acceptRuntimeMetadata(store: store, binding: binding)
    let list = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 1)))
    #expect(
      try await store.acceptList(
        [summary(1, repository: binding.repositoryID)], for: list, source: .cache(.fresh)))
    let current = try #require(
      await store.beginCurrentRead(
        binding: binding, query: try currentQuery(repository: binding.repositoryID, generation: 1)))
    #expect(
      try await store.acceptCurrent(
        summary(1, repository: binding.repositoryID), for: current, source: .runtime))
    await store.invalidateCurrent(localRepositoryID: binding.localRepositoryID)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value??.id.number == 1)
    #expect(model?.current.refreshState == .idle)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value?.count == 1)

    await store.bind(try self.binding(generation: 2))
    let rebound = await store.model(for: binding.localRepositoryID)
    #expect(rebound?.current.value??.id.number == 1)
    #expect(rebound?.current.refreshState == .idle)
  }

  @Test
  func branchHeadABARejectsOldCurrentWhileListResultsReturnToTheirOriginBucket() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let oldA = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 1, head: "a")))
    _ = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 2, head: "b")))
    let newestA = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 3, head: "a")))
    #expect(await store.acceptCurrent(nil, for: oldA, source: .runtime) == false)
    #expect(await store.acceptCurrent(nil, for: newestA, source: .runtime))

    await store.selectFilter(.open, for: binding.localRepositoryID)
    let open = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 1)))
    await store.selectFilter(.closed, for: binding.localRepositoryID)
    #expect(await store.acceptList([], for: open, source: .runtime))
    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.selectedFilter == .closed)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value == [])
  }

  @Test
  func pendingAndFailedCurrentReadRetainsValue() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    try await acceptRuntimeMetadata(store: store, binding: binding)
    let accepted = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 1)))
    let summary = try summary(1, repository: binding.repositoryID)
    #expect(await store.acceptCurrent(summary, for: accepted, source: .runtime))
    let pending = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 2)))
    #expect(await store.model(for: binding.localRepositoryID)?.current.value == summary)
    await store.failCurrent(.timeout, for: pending)
    #expect(await store.model(for: binding.localRepositoryID)?.current.value == summary)
  }

  @Test
  func ownerReceiptDropsReadsStartedBeforeInvalidation() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let oldSummary = try summary(1, repository: binding.repositoryID)
    let unaffected = try summary(2, repository: binding.repositoryID)
    let currentQuery = try currentQuery(repository: binding.repositoryID, generation: 1)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    let initial = try #require(await store.beginListRead(binding: binding, query: listQuery))
    #expect(await store.acceptList([oldSummary, unaffected], for: initial, source: .runtime))
    let oldList = try #require(await store.beginListRead(binding: binding, query: listQuery))
    let oldCurrent = try #require(
      await store.beginCurrentRead(binding: binding, query: currentQuery))

    await store.invalidateMutationProjections(binding: binding, pullRequestID: oldSummary.id)
    #expect(await store.acceptList([oldSummary], for: oldList, source: .runtime) == false)
    #expect(await store.acceptCurrent(oldSummary, for: oldCurrent, source: .runtime) == false)
    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.lists[listQuery.selection]?.value == [unaffected])
    #expect(model?.current.value == nil)
  }

  @Test
  func selectedFilterChangeRetainsList() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    try await acceptRuntimeMetadata(store: store, binding: binding)
    let read = try #require(
      await store.beginListRead(
        binding: binding,
        query: GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 1)))
    let summary = try summary(1, repository: binding.repositoryID)
    #expect(await store.acceptList([summary], for: read, source: .runtime))
    await store.selectFilter(.closed, for: binding.localRepositoryID)

    #expect(
      await store.model(for: binding.localRepositoryID)?
        .lists[GitHubPullRequestListSelection(filter: .open)]?.value == [summary])
  }

  @Test
  func branchScopeAndStateCombinationsKeepIndependentBuckets() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let allBranches = GitHubPullRequestListSelection(filter: .open)
    let currentBranch = GitHubPullRequestListSelection(
      filter: .open,
      currentBranch: try GitHubPullRequestCurrentBranchScope(
        localFullRef: "refs/heads/topic", remoteName: "origin", headFullRef: "refs/heads/topic"))
    let allQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: allBranches, generation: 1)
    let currentQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: currentBranch, generation: 1)
    let allRead = try #require(
      await store.beginListRead(binding: binding, query: allQuery))
    let allSummary = try summary(1, repository: binding.repositoryID)
    #expect(await store.acceptList([allSummary], for: allRead, source: .runtime))
    let currentRead = try #require(
      await store.beginListRead(binding: binding, query: currentQuery))
    let currentSummary = try summary(2, repository: binding.repositoryID)
    #expect(await store.acceptList([currentSummary], for: currentRead, source: .runtime))
    #expect(await store.selectList(currentBranch, for: binding.localRepositoryID))

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.lists[allBranches]?.value == [allSummary])
    #expect(model?.lists[currentBranch]?.value == [currentSummary])
    #expect(model?.selectedList == currentBranch)
  }

  @Test
  func rebindingTheSameRepositoryKeepsHeldDataAndAcceptsANewRead() async throws {
    let first = try binding(generation: 1)
    let held = try summary(1, repository: first.repositoryID)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in [held] },
        checks: { _ in
          GitHubCheckSummary(
            counts: try GitHubCheckCounts(pass: 1), headObjectID: held.headObjectID)
        }))
    await store.bind(first)
    try await acceptRuntimeMetadata(store: store, binding: first)
    await store.selectFilter(.all, for: first.localRepositoryID)
    let query = try GitHubPullRequestListQuery(
      repositoryID: first.repositoryID, filter: .all, generation: 1)
    #expect(await store.refreshList(binding: first, query: query))
    #expect(await store.refreshOpenChecks(binding: first, selection: query.selection))
    let interrupted = try #require(await store.beginListRead(binding: first, query: query))

    let second = try binding(generation: 2)
    await store.bind(second)

    let model = try #require(await store.model(for: first.localRepositoryID))
    #expect(model.selectedFilter == .all)
    #expect(model.lists[query.selection]?.value == [held])
    #expect(model.checks[held.id]?.value?.overallStatus == .passing)
    // Shown, but not as a runtime answer that could authorise a mutation.
    #expect(model.metadata.value?.defaultBranch == "main")
    #expect(model.metadata.source == .cache(.stale))
    #expect(model.current.value == nil)
    #expect(await store.acceptList([], for: interrupted, source: .runtime) == false)
    #expect(await store.refreshList(binding: second, query: query))
    #expect(
      await store.model(for: first.localRepositoryID)?.lists[query.selection]?.refreshState
        == .accepted)

    await store.bind(try binding(repository: "base/other", generation: 3))
    let other = try #require(await store.model(for: first.localRepositoryID))
    #expect(other.lists.isEmpty)
    #expect(other.checks.isEmpty)
    #expect(other.metadata.value == nil)
  }

  @Test
  func createKeepsRowsAndDropsTheOlderListAnswer() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let held = try summary(1, repository: binding.repositoryID)
    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    let initial = try #require(await store.beginListRead(binding: binding, query: query))
    #expect(await store.acceptList([held], for: initial, source: .runtime))
    let older = try #require(await store.beginListRead(binding: binding, query: query))

    await store.invalidateMutationProjections(binding: binding, pullRequestID: nil)

    #expect(await store.acceptList([], for: older, source: .runtime) == false)
    let list = await store.model(for: binding.localRepositoryID)?.lists[query.selection]
    #expect(list?.value == [held])
    #expect(list?.refreshState == .idle)
  }

  @Test
  func repeatedRefreshesCoalesceOnlyWithinTheSameBucket() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let open = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    let closed = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .closed, generation: 1)

    guard case .started = await store.beginListRefresh(binding: binding, query: open) else {
      Issue.record("Expected the first refresh to start")
      return
    }
    #expect(await store.beginListRefresh(binding: binding, query: open) == .inFlight)
    guard case .started = await store.beginListRefresh(binding: binding, query: closed) else {
      Issue.record("Expected another bucket to refresh independently")
      return
    }
  }

  @Test
  func staleListRemainsVisibleAndPendingUntilItsRefreshCompletes() async throws {
    let binding = try binding(generation: 1)
    let cached = try summary(1, repository: binding.repositoryID)
    let runtime = try summary(2, repository: binding.repositoryID)
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [cached], freshness: .stale) },
      saveList: { _, _, _ in }, loadUnresolved: { [] }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in throw GitHubServiceError.timeout },
        list: { _ in [runtime] }),
      persistence: persistence)
    await store.bind(binding)
    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)

    guard
      case .started(let token) = await store.projectListCache(
        binding: binding, query: query)
    else {
      Issue.record("Expected stale cache to require a refresh")
      return
    }
    let pending = await store.model(for: binding.localRepositoryID)?.lists[query.selection]
    #expect(pending?.value == [cached])
    #expect(pending?.refreshState == .pending)
    #expect(await store.beginListRefresh(binding: binding, query: query) == .inFlight)

    #expect(await store.refreshList(binding: binding, query: query, token: token))
    let accepted = await store.model(for: binding.localRepositoryID)?.lists[query.selection]
    #expect(accepted?.value == [runtime])
    #expect(accepted?.refreshState == .accepted)
  }

  @Test
  func appliedCreateRefreshProjectsCacheThenForcesCurrentAndListReadback() async throws {
    let binding = try binding(generation: 4)
    let currentQuery = try currentQuery(repository: binding.repositoryID, generation: 9)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let cachedCurrent = try summary(1, repository: binding.repositoryID)
    let runtimeCurrent = try summary(2, repository: binding.repositoryID)
    let runtimeList = [try summary(3, repository: binding.repositoryID)]
    let calls = RepositoryAcquisitionRecorder(
      metadata: metadata, cachedCurrent: cachedCurrent, runtimeCurrent: runtimeCurrent,
      runtimeList: runtimeList)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in try await calls.readMetadata(binding) },
        current: { query in try await calls.readCurrent(query) },
        list: { query in try await calls.readList(query) }),
      persistence: persistence(calls))
    await store.bind(binding)
    await store.selectFilter(.closed, for: binding.localRepositoryID)

    #expect(await store.refreshAfterAppliedCreate(binding: binding, currentQuery: currentQuery))

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.metadata.value == metadata)
    #expect(model?.metadata.freshness == .fresh)
    #expect(model?.current.value == runtimeCurrent)
    #expect(model?.current.freshness == .fresh)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .closed)]?.value == runtimeList)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .closed)]?.freshness == .fresh)
    let events = await calls.events
    // Cache projection comes first; the three readbacks then overlap, so only each slice's
    // own read-then-save order is fixed.
    #expect(
      Array(events.prefix(3)) == [
        "load-metadata:/tmp/local-repo:base/repo",
        "load-current:/tmp/local-repo:9",
        "load-list:/tmp/local-repo:closed:9",
      ])
    let readback = ["metadata", "current", "list"].map { slice in
      events.dropFirst(3).filter { $0.hasPrefix("read-\(slice)") || $0.hasPrefix("save-\(slice)") }
    }
    #expect(
      readback == [
        ["read-metadata:4", "save-metadata:/tmp/local-repo:base/repo"],
        ["read-current:9", "save-current:/tmp/local-repo:9:2"],
        ["read-list:closed:9", "save-list:/tmp/local-repo:closed:9:3"],
      ])
    #expect(events.count == 9)
  }

  @Test
  func metadataFailureNeverAcceptsMetadataWhileKeepingCacheVisible() async throws {
    let binding = try binding(generation: 5)
    let currentQuery = try currentQuery(repository: binding.repositoryID, generation: 8)
    let recorder = try MetadataFailureRecorder(repository: binding.repositoryID)
    let store = GitHubRepositoryStore(
      readers: recorder.readers(), persistence: recorder.persistence())
    await store.bind(binding)

    #expect(await store.sync(binding: binding, currentQuery: currentQuery) == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.metadata.value == recorder.metadata)
    #expect(model?.metadata.lastError == .authenticationRequired)
    #expect(model?.current.value??.id.number == 10)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value?.first?.id.number == 11)
    // The slice reads overlap the metadata read, so they are issued, but sync still fails
    // and metadata is never saved.
    #expect(Set(await recorder.reads) == ["metadata", "current", "list"])
    #expect(await recorder.saves.contains("metadata") == false)
  }

  @Test
  func failedStaleRefreshRetainsCachedSliceWithoutDisturbingFreshSlices() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 2)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let cachedCurrent = try summary(1, repository: binding.repositoryID)
    let reads = ReaderCounter()
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in GitHubCachedProjection(value: metadata, freshness: .fresh) },
      saveRepository: { _, _ in },
      loadCurrent: { _, _ in GitHubCachedProjection(value: cachedCurrent, freshness: .stale) },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in }, loadUnresolved: { [] }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          await reads.record()
          return metadata
        },
        current: { _ in
          await reads.record()
          throw GitHubServiceError.timeout
        },
        list: { _ in
          await reads.record()
          return []
        }),
      persistence: persistence)
    await store.bind(binding)

    #expect(await store.sync(binding: binding, currentQuery: query) == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(await reads.count == 3)
    #expect(model?.metadata.value == metadata)
    #expect(model?.metadata.refreshState == .accepted)
    #expect(model?.current.value == cachedCurrent)
    #expect(model?.current.refreshState == .failedRetainingData)
    #expect(model?.current.lastError == .timeout)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value == [])
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.refreshState == .accepted)
  }

  @Test
  func suspendedCurrentCacheCannotOverwriteSameRepositoryBranchABA() async throws {
    let binding = try binding(generation: 1)
    let cache = try SuspendedRepositoryCache(
      repository: binding.repositoryID, suspendedSlice: .current)
    let store = GitHubRepositoryStore(
      readers: cache.readers(), persistence: cache.persistence())
    await store.bind(binding)
    let oldA = try currentQuery(repository: binding.repositoryID, generation: 1, head: "a")
    let branchB = try currentQuery(repository: binding.repositoryID, generation: 2, head: "b")
    let newA = try currentQuery(repository: binding.repositoryID, generation: 3, head: "a")

    let oldSync = Task { await store.projectCache(binding: binding, currentQuery: oldA) }
    await cache.waitUntilSuspended()
    #expect(await store.projectCache(binding: binding, currentQuery: branchB))
    #expect(await store.projectCache(binding: binding, currentQuery: newA))
    await cache.resume()
    #expect(await oldSync.value == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value??.id.number == 3)
    #expect(await cache.readerEvents.isEmpty)
    #expect(await cache.saveEvents.isEmpty)
  }

  @Test
  func suspendedSelectedListCacheCannotOverwriteFilterABA() async throws {
    let binding = try binding(generation: 1)
    let cache = try SuspendedRepositoryCache(
      repository: binding.repositoryID, suspendedSlice: .list)
    let store = GitHubRepositoryStore(
      readers: cache.readers(), persistence: cache.persistence())
    await store.bind(binding)
    let oldOpen = try currentQuery(repository: binding.repositoryID, generation: 1)
    let closed = try currentQuery(repository: binding.repositoryID, generation: 2)
    let newOpen = try currentQuery(repository: binding.repositoryID, generation: 3)

    let oldSync = Task { await store.projectCache(binding: binding, currentQuery: oldOpen) }
    await cache.waitUntilSuspended()
    await store.selectFilter(.closed, for: binding.localRepositoryID)
    #expect(await store.projectCache(binding: binding, currentQuery: closed))
    await store.selectFilter(.open, for: binding.localRepositoryID)
    #expect(await store.projectCache(binding: binding, currentQuery: newOpen))
    await cache.resume()
    #expect(await oldSync.value == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value?.first?.id.number == 3)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .closed)]?.value?.first?.id.number == 2)
    #expect(await cache.readerEvents.isEmpty)
    #expect(await cache.saveEvents.isEmpty)
  }

  @Test
  func currentFailureStillAcquiresSelectedList() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let summary = try summary(9, repository: binding.repositoryID)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in throw GitHubServiceError.timeout },
        list: { _ in [summary] }))
    await store.bind(binding)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let metadataToken = try #require(await store.beginMetadataRead(binding: binding))
    #expect(await store.acceptMetadata(metadata, for: metadataToken, source: .runtime))

    #expect(await store.syncCurrentAndList(binding: binding, currentQuery: query) == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.refreshState == .failedRetainingData)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.refreshState == .accepted)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .open)]?.source == .runtime)
    #expect(model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value == [summary])
  }

  @Test
  func currentInvalidationRejectsSuspendedCacheTokenBeforeReaderOrSave() async throws {
    let binding = try binding(generation: 1)
    let cache = try SuspendedRepositoryCache(
      repository: binding.repositoryID, suspendedSlice: .current)
    let store = GitHubRepositoryStore(
      readers: cache.readers(), persistence: cache.persistence())
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)

    let sync = Task { await store.projectCache(binding: binding, currentQuery: query) }
    await cache.waitUntilSuspended()
    await store.invalidateCurrent(localRepositoryID: binding.localRepositoryID)
    let replacement = try currentQuery(repository: binding.repositoryID, generation: 2)
    #expect(await store.projectCache(binding: binding, currentQuery: replacement))
    await cache.resume()
    #expect(await sync.value == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value??.id.number == 2)
    #expect(await cache.readerEvents.isEmpty)
    #expect(await cache.saveEvents.isEmpty)
  }

  private func binding(repository: String = "base/repo", generation: Int) throws
    -> GitHubRepositoryBinding
  {
    try GitHubRepositoryBinding(
      localRepositoryID: GitRepositoryID(root: "/tmp/local-repo"),
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: repository),
      contextGeneration: generation)
  }

  private func acceptRuntimeMetadata(
    store: GitHubRepositoryStore, binding: GitHubRepositoryBinding
  ) async throws {
    let token = try #require(await store.beginMetadataRead(binding: binding))
    #expect(
      try await store.acceptMetadata(
        GitHubRepositoryMetadata(
          repositoryID: binding.repositoryID,
          url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main"),
        for: token, source: .runtime))
  }

  private func currentQuery(repository: GitHubRepositoryID, generation: Int, head: Character = "a")
    throws -> GitHubCurrentBranchQueryIdentity
  {
    let object = try GitObjectID(String(repeating: head, count: 40))
    return try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/topic", localHeadObjectID: object,
      head: GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: "refs/heads/topic", objectID: object),
      generation: generation)
  }

  private func summary(_ number: Int, repository: GitHubRepositoryID) throws
    -> GitHubPullRequestSummary
  {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "PR \(number)",
      state: .open,
      isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)), headRepositoryID: repository,
      crossRepository: .no, mergeability: .mergeable,
      url: URL(string: "https://\(repository.host)/\(repository.nameWithOwner)/pull/\(number)")!,
      updatedAt: Date())
  }

  private func persistence(_ calls: RepositoryAcquisitionRecorder) -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      loadRepository: { local, repository in
        await calls.loadMetadata(local: local, repository: repository)
      },
      saveRepository: { local, metadata in await calls.saveMetadata(local: local, metadata) },
      loadCurrent: { local, query in await calls.loadCurrent(local: local, query: query) },
      saveCurrent: { local, query, value in
        await calls.saveCurrent(local: local, query: query, value: value)
      },
      loadList: { local, query in await calls.loadList(local: local, query: query) },
      saveList: { local, query, value in
        await calls.saveList(local: local, query: query, value: value)
      },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }
}

private actor ReaderCounter {
  private(set) var count = 0
  func record() { count += 1 }
}

private actor RepositoryAcquisitionRecorder {
  let metadata: GitHubRepositoryMetadata
  let cachedCurrent: GitHubPullRequestSummary
  let runtimeCurrent: GitHubPullRequestSummary
  let runtimeList: [GitHubPullRequestSummary]
  private(set) var events: [String] = []

  init(
    metadata: GitHubRepositoryMetadata, cachedCurrent: GitHubPullRequestSummary,
    runtimeCurrent: GitHubPullRequestSummary, runtimeList: [GitHubPullRequestSummary]
  ) {
    self.metadata = metadata
    self.cachedCurrent = cachedCurrent
    self.runtimeCurrent = runtimeCurrent
    self.runtimeList = runtimeList
  }

  func loadMetadata(local: GitRepositoryID, repository: GitHubRepositoryID)
    -> GitHubCachedProjection<GitHubRepositoryMetadata>?
  {
    events.append("load-metadata:\(local.root):\(repository.nameWithOwner)")
    return GitHubCachedProjection(value: metadata, freshness: .fresh)
  }

  func saveMetadata(local: GitRepositoryID, _ metadata: GitHubRepositoryMetadata) {
    events.append("save-metadata:\(local.root):\(metadata.repositoryID.nameWithOwner)")
  }

  func loadCurrent(local: GitRepositoryID, query: GitHubCurrentBranchQueryIdentity)
    -> GitHubCachedProjection<GitHubPullRequestSummary?>?
  {
    events.append("load-current:\(local.root):\(query.generation)")
    return GitHubCachedProjection(value: cachedCurrent, freshness: .fresh)
  }

  func saveCurrent(
    local: GitRepositoryID, query: GitHubCurrentBranchQueryIdentity,
    value: GitHubPullRequestSummary?
  ) {
    events.append("save-current:\(local.root):\(query.generation):\(value?.id.number ?? 0)")
  }

  func loadList(local: GitRepositoryID, query: GitHubPullRequestListQuery)
    -> GitHubCachedProjection<[GitHubPullRequestSummary]>?
  {
    events.append("load-list:\(local.root):\(query.filter.rawValue):\(query.generation)")
    return GitHubCachedProjection(value: [], freshness: .fresh)
  }

  func saveList(
    local: GitRepositoryID, query: GitHubPullRequestListQuery,
    value: [GitHubPullRequestSummary]
  ) {
    events.append(
      "save-list:\(local.root):\(query.filter.rawValue):\(query.generation):\(value.first?.id.number ?? 0)"
    )
  }

  func readMetadata(_ binding: GitHubRepositoryBinding) throws -> GitHubRepositoryMetadata {
    events.append("read-metadata:\(binding.contextGeneration)")
    return metadata
  }

  func readCurrent(_ query: GitHubCurrentBranchQueryIdentity) throws
    -> GitHubPullRequestSummary?
  {
    events.append("read-current:\(query.generation)")
    return runtimeCurrent
  }

  func readList(_ query: GitHubPullRequestListQuery) throws -> [GitHubPullRequestSummary] {
    events.append("read-list:\(query.filter.rawValue):\(query.generation)")
    return runtimeList
  }
}

private actor SuspendedRepositoryCache {
  enum Slice { case current, list }

  let repository: GitHubRepositoryID
  let suspendedSlice: Slice
  let metadata: GitHubRepositoryMetadata
  private var continuation: CheckedContinuation<Void, Never>?
  private var suspended = false
  private var didSuspend = false
  private(set) var readerEvents: [String] = []
  private(set) var saveEvents: [String] = []

  init(repository: GitHubRepositoryID, suspendedSlice: Slice) throws {
    self.repository = repository
    self.suspendedSlice = suspendedSlice
    self.metadata = try GitHubRepositoryMetadata(
      repositoryID: repository, url: URL(string: "https://github.com/base/repo")!,
      defaultBranch: "main")
  }

  nonisolated func readers() -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { binding in try await self.readMetadata(binding) },
      current: { query in try await self.readCurrent(query) },
      list: { query in try await self.readList(query) })
  }

  nonisolated func persistence() -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      loadRepository: { _, _ in await self.loadMetadata() },
      saveRepository: { _, _ in await self.recordSave("metadata") },
      loadCurrent: { _, query in try await self.loadCurrent(query) },
      saveCurrent: { _, query, _ in await self.recordSave("current:\(query.generation)") },
      loadList: { _, query in try await self.loadList(query) },
      saveList: { _, query, _ in await self.recordSave("list:\(query.generation)") },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  func loadMetadata() -> GitHubCachedProjection<GitHubRepositoryMetadata> {
    GitHubCachedProjection(value: metadata, freshness: .fresh)
  }

  func loadCurrent(_ query: GitHubCurrentBranchQueryIdentity) async throws
    -> GitHubCachedProjection<GitHubPullRequestSummary?>
  {
    if suspendedSlice == .current && query.generation == 1 { await suspendOnce() }
    return GitHubCachedProjection(
      value: try summary(query.generation),
      freshness: suspendedSlice == .current && query.generation == 1 ? .stale : .fresh)
  }

  func loadList(_ query: GitHubPullRequestListQuery) async throws
    -> GitHubCachedProjection<[GitHubPullRequestSummary]>
  {
    if suspendedSlice == .list && query.generation == 1 { await suspendOnce() }
    return GitHubCachedProjection(
      value: [try summary(query.generation)],
      freshness: suspendedSlice == .list && query.generation == 1 ? .stale : .fresh)
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }

  func readMetadata(_: GitHubRepositoryBinding) throws -> GitHubRepositoryMetadata {
    readerEvents.append("metadata")
    return metadata
  }

  func readCurrent(_ query: GitHubCurrentBranchQueryIdentity) throws
    -> GitHubPullRequestSummary?
  {
    readerEvents.append("current:\(query.generation)")
    return try summary(query.generation + 10)
  }

  func readList(_ query: GitHubPullRequestListQuery) throws -> [GitHubPullRequestSummary] {
    readerEvents.append("list:\(query.generation)")
    return [try summary(query.generation + 10)]
  }

  func recordSave(_ event: String) { saveEvents.append(event) }

  private func suspendOnce() async {
    guard !didSuspend else { return }
    didSuspend = true
    suspended = true
    await withCheckedContinuation { continuation = $0 }
  }

  private func summary(_ number: Int) throws -> GitHubPullRequestSummary {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "PR \(number)",
      state: .open, isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      url: URL(string: "https://github.com/base/repo/pull/\(number)")!, updatedAt: Date())
  }
}

private actor MetadataFailureRecorder {
  let metadata: GitHubRepositoryMetadata
  let current: GitHubPullRequestSummary
  let list: GitHubPullRequestSummary
  private(set) var reads: [String] = []
  private(set) var saves: [String] = []

  init(repository: GitHubRepositoryID) throws {
    metadata = try GitHubRepositoryMetadata(
      repositoryID: repository, url: URL(string: "https://github.com/base/repo")!,
      defaultBranch: "main")
    current = try Self.summary(10, repository: repository)
    list = try Self.summary(11, repository: repository)
  }

  nonisolated func readers() -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { _ in try await self.readMetadata() },
      current: { _ in await self.readCurrent() },
      list: { _ in await self.readList() })
  }

  nonisolated func persistence() -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      loadRepository: { _, _ in await self.loadMetadata() },
      saveRepository: { _, _ in await self.recordSave("metadata") },
      loadCurrent: { _, _ in await self.loadCurrent() },
      saveCurrent: { _, _, _ in await self.recordSave("current") },
      loadList: { _, _ in await self.loadList() },
      saveList: { _, _, _ in await self.recordSave("list") },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  func loadMetadata() -> GitHubCachedProjection<GitHubRepositoryMetadata> {
    GitHubCachedProjection(value: metadata, freshness: .fresh)
  }

  func loadCurrent() -> GitHubCachedProjection<GitHubPullRequestSummary?> {
    GitHubCachedProjection(value: current, freshness: .fresh)
  }

  func loadList() -> GitHubCachedProjection<[GitHubPullRequestSummary]> {
    GitHubCachedProjection(value: [list], freshness: .fresh)
  }

  func readMetadata() throws -> GitHubRepositoryMetadata {
    reads.append("metadata")
    throw GitHubServiceError.authenticationRequired(candidateHost: metadata.repositoryID.host)
  }

  func readCurrent() -> GitHubPullRequestSummary? {
    reads.append("current")
    return current
  }

  func readList() -> [GitHubPullRequestSummary] {
    reads.append("list")
    return [list]
  }

  func recordSave(_ value: String) { saves.append(value) }

  nonisolated private static func summary(
    _ number: Int, repository: GitHubRepositoryID
  ) throws -> GitHubPullRequestSummary {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "PR \(number)",
      state: .open, isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      url: URL(string: "https://github.com/base/repo/pull/\(number)")!, updatedAt: Date())
  }
}
