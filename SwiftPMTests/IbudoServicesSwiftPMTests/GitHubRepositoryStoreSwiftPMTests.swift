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
    #expect(model?.lists[.closed]?.value == [])
    #expect(model?.lists[.open] == nil)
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
    #expect(await store.model(for: binding.localRepositoryID)?.lists[.open]?.value?.count == 1)
    let empty = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 3)))
    #expect(await store.acceptList([], for: empty, source: .runtime))
    #expect(await store.model(for: binding.localRepositoryID)?.lists[.open]?.value == [])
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
  func localHeadInvalidationClearsOnlyCurrentAndRuntimeTargets() async throws {
    let store = GitHubRepositoryStore(targetIDGenerator: { "target-1" })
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
    let target = try #require(await store.targetIDs(for: binding.localRepositoryID).first)

    await store.invalidateCurrent(localRepositoryID: binding.localRepositoryID)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value == nil)
    #expect(model?.lists[.open]?.value?.count == 1)
    #expect(await store.pullRequest(forTargetID: target) == nil)
  }

  @Test
  func cacheProjectionNeverCreatesMutationAuthority() async throws {
    let store = GitHubRepositoryStore(targetIDGenerator: { "target-cache" })
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let read = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 1)))
    #expect(
      try await store.acceptList(
        [summary(1, repository: binding.repositoryID)], for: read, source: .cache(.fresh)))
    #expect(await store.targetIDs(for: binding.localRepositoryID).isEmpty)
  }

  @Test
  func branchHeadABAAndFilterMismatchRejectLateResultsWithoutRepoRebinding() async throws {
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
    #expect(await store.acceptList([], for: open, source: .runtime) == false)
  }

  @Test
  func acceptedRuntimeTargetsAreReplacedAndInvalidatedWithBinding() async throws {
    let ids = TargetIDSequence()
    let store = GitHubRepositoryStore(targetIDGenerator: ids.next)
    let binding = try binding(generation: 1)
    await store.bind(binding)
    try await acceptRuntimeMetadata(store: store, binding: binding)
    let first = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 1)))
    #expect(
      try await store.acceptList(
        [summary(1, repository: binding.repositoryID)], for: first, source: .runtime))
    let oldTarget = try #require(await store.targetIDs(for: binding.localRepositoryID).first)
    let replacement = try #require(
      await store.beginListRead(
        binding: binding,
        query: try GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID, filter: .open, generation: 2)))
    #expect(
      try await store.acceptList(
        [summary(2, repository: binding.repositoryID)], for: replacement, source: .runtime))
    #expect(await store.pullRequest(forTargetID: oldTarget) == nil)
    let newTarget = try #require(await store.targetIDs(for: binding.localRepositoryID).first)
    await store.detach(localRepositoryID: binding.localRepositoryID)
    #expect(await store.pullRequest(forTargetID: newTarget) == nil)
  }

  @Test
  func pendingAndFailedCurrentReadRetainsValueButRevokesOldTarget() async throws {
    let store = GitHubRepositoryStore(targetIDGenerator: { "current-target" })
    let binding = try binding(generation: 1)
    await store.bind(binding)
    try await acceptRuntimeMetadata(store: store, binding: binding)
    let accepted = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 1)))
    let summary = try summary(1, repository: binding.repositoryID)
    #expect(await store.acceptCurrent(summary, for: accepted, source: .runtime))
    let target = try #require(await store.targetIDs(for: binding.localRepositoryID).first)

    let pending = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 2)))
    #expect(await store.pullRequest(forTargetID: target) == nil)
    #expect(await store.model(for: binding.localRepositoryID)?.current.value == summary)
    await store.failCurrent(.timeout, for: pending)
    #expect(await store.pullRequest(forTargetID: target) == nil)
    #expect(await store.model(for: binding.localRepositoryID)?.current.value == summary)
  }

  @Test
  func selectedFilterChangeRetainsListButRevokesItsOldTarget() async throws {
    let store = GitHubRepositoryStore(targetIDGenerator: { "list-target" })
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
    let target = try #require(await store.targetIDs(for: binding.localRepositoryID).first)

    await store.selectFilter(.closed, for: binding.localRepositoryID)

    #expect(await store.pullRequest(forTargetID: target) == nil)
    #expect(await store.model(for: binding.localRepositoryID)?.lists[.open]?.value == [summary])
  }

  @Test
  func panelObservationDoesNotReadUntilExplicitAcquisition() async throws {
    let reads = ReaderCounter()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          await reads.record()
          return try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
        },
        current: { _ in
          await reads.record()
          return nil
        },
        list: { _ in
          await reads.record()
          return []
        }))
    let binding = try binding(generation: 1)
    await store.observePanel(.opened, binding: binding)
    await store.observePanel(.focused, binding: binding)
    await store.observePanel(.retargeted, binding: binding)
    #expect(await reads.count == 0)

    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    #expect(await store.acquireList(binding: binding, query: query))
    #expect(await reads.count == 1)
    await store.selectFilter(.closed, for: binding.localRepositoryID)
    #expect(await store.acquireList(binding: binding, query: query) == false)
    #expect(await reads.count == 1)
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
    #expect(model?.lists[.closed]?.value == runtimeList)
    #expect(model?.lists[.closed]?.freshness == .fresh)
    #expect(await store.targetIDs(for: binding.localRepositoryID).count == 2)
    #expect(
      await calls.events == [
        "load-metadata:/tmp/local-repo:base/repo",
        "load-current:/tmp/local-repo:9",
        "load-list:/tmp/local-repo:closed:9",
        "read-metadata:4",
        "save-metadata:/tmp/local-repo:base/repo",
        "read-current:9",
        "save-current:/tmp/local-repo:9:2",
        "read-list:closed:9",
        "save-list:/tmp/local-repo:closed:9:3",
      ])
  }

  @Test
  func metadataFailureStopsAuthoritativeSliceReadsWhileKeepingCacheVisible() async throws {
    let binding = try binding(generation: 5)
    let currentQuery = try currentQuery(repository: binding.repositoryID, generation: 8)
    let recorder = try MetadataFailureRecorder(repository: binding.repositoryID)
    let store = GitHubRepositoryStore(
      targetIDGenerator: { "forbidden-target" }, readers: recorder.readers(),
      persistence: recorder.persistence())
    await store.bind(binding)

    #expect(await store.sync(binding: binding, currentQuery: currentQuery) == false)

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.metadata.value == recorder.metadata)
    #expect(model?.metadata.lastError == .authenticationRequired)
    #expect(model?.current.value??.id.number == 10)
    #expect(model?.lists[.open]?.value?.first?.id.number == 11)
    #expect(await recorder.reads == ["metadata"])
    #expect(await recorder.saves.isEmpty)
    #expect(await store.targetIDs(for: binding.localRepositoryID).isEmpty)
    #expect(await store.pullRequest(forTargetID: "forbidden-target") == nil)
  }

  @Test
  func metadataRevalidationRevokesPreviouslyAcceptedTarget() async throws {
    let store = GitHubRepositoryStore(targetIDGenerator: { "target" })
    let binding = try binding(generation: 1)
    await store.bind(binding)
    let metadataRead = try #require(await store.beginMetadataRead(binding: binding))
    #expect(
      try await store.acceptMetadata(
        GitHubRepositoryMetadata(
          repositoryID: binding.repositoryID,
          url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main"),
        for: metadataRead, source: .runtime))
    let current = try #require(
      await store.beginCurrentRead(
        binding: binding,
        query: try currentQuery(repository: binding.repositoryID, generation: 1)))
    #expect(
      try await store.acceptCurrent(
        summary(1, repository: binding.repositoryID), for: current, source: .runtime))
    #expect(await store.pullRequest(forTargetID: "target") != nil)

    let revalidation = try #require(await store.beginMetadataRead(binding: binding))
    #expect(await store.pullRequest(forTargetID: "target") == nil)
    await store.failMetadata(.authenticationRequired, for: revalidation)
    #expect(await store.pullRequest(forTargetID: "target") == nil)
    #expect(await store.model(for: binding.localRepositoryID)?.current.value??.id.number == 1)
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
      cacheTTL: 60,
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
    #expect(model?.lists[.open]?.value == [])
    #expect(model?.lists[.open]?.refreshState == .accepted)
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
    #expect(model?.lists[.open]?.value?.first?.id.number == 3)
    #expect(model?.lists[.closed]?.value?.first?.id.number == 2)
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
    #expect(model?.lists[.open]?.refreshState == .accepted)
    #expect(model?.lists[.open]?.source == .runtime)
    #expect(model?.lists[.open]?.value == [summary])
  }

  @Test
  func syncChecksOnlyCurrentPullRequestAndAcceptsUnrelatedListRows() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let current = try summary(1, repository: binding.repositoryID)
    let unrelated = try summary(2, repository: binding.repositoryID)
    let checked = PullRequestCheckRecorder(failingID: unrelated.id)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let store = GitHubRepositoryStore(readers: GitHubRepositoryReaders(
      metadata: { _ in metadata }, current: { _ in current }, list: { _ in [unrelated] },
      checks: { try await checked.read($0) }))
    await store.bind(binding)

    #expect(await store.sync(binding: binding, currentQuery: query))

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value == current)
    #expect(model?.lists[.open]?.value == [unrelated])
    #expect(await checked.ids == [current.id])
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
      crossRepository: .no, mergeability: .mergeable, mergeState: .clean,
      url: URL(string: "https://\(repository.host)/\(repository.nameWithOwner)/pull/\(number)")!,
      updatedAt: Date())
  }

  private func persistence(_ calls: RepositoryAcquisitionRecorder) -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      cacheTTL: 60,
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

private actor PullRequestCheckRecorder {
  let failingID: GitHubPullRequestID
  private(set) var ids: [GitHubPullRequestID] = []

  init(failingID: GitHubPullRequestID) { self.failingID = failingID }

  func read(_ id: GitHubPullRequestID) throws -> GitHubCheckSummary {
    ids.append(id)
    if id == failingID { throw GitHubServiceError.timeout }
    return try GitHubCheckSummary(counts: GitHubCheckCounts(pass: 1))
  }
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
      cacheTTL: 60,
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
      mergeState: .clean,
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
      cacheTTL: 60,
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
      mergeState: .clean,
      url: URL(string: "https://github.com/base/repo/pull/\(number)")!, updatedAt: Date())
  }
}

private final class TargetIDSequence: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func next() -> String {
    lock.lock()
    defer { lock.unlock() }
    value += 1
    return "target-\(value)"
  }
}
