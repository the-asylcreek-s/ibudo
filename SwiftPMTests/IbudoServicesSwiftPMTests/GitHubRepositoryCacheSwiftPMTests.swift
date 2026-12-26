import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubRepositoryCacheSwiftPMTests")
struct GitHubRepositoryCacheSwiftPMTests {
  @Test
  func missingCacheFinishesIdleAndAllowsExplicitRefresh() async throws {
    let store = GitHubRepositoryStore()
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    await store.bind(binding)
    #expect(await store.projectCache(binding: binding, currentQuery: query))
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.metadata.refreshState == .idle)
    #expect(model.current.refreshState == .idle)
    #expect(model.lists[.initial]?.refreshState == .idle)
    let list = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: .initial, generation: 1)
    guard case .started = await store.beginListRefresh(binding: binding, query: list) else {
      Issue.record("Cache restoration must not leave a phantom refresh in flight")
      return
    }
  }

  @Test
  func restoringAgainKeepsTheRepositoryDetailsGitHubGave() async throws {
    let binding = try binding(generation: 1)
    func metadata(_ defaultBranch: String) throws -> GitHubRepositoryMetadata {
      try GitHubRepositoryMetadata(
        repositoryID: binding.repositoryID,
        url: URL(string: "https://github.com/base/repo")!, defaultBranch: defaultBranch)
    }
    let live = try metadata("dev")
    let saved = try metadata("main")
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in live }, current: { _ in nil }, list: { _ in [] }),
      persistence: GitHubPersistenceAdapter(
        loadRepository: { _, _ in GitHubCachedProjection(value: saved, freshness: .fresh) },
        saveRepository: { _, _ in },
        loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
        loadList: { _, _ in nil }, saveList: { _, _, _ in },
        loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in }))
    await store.bind(binding)
    #expect(await store.projectCache(binding: binding, currentQuery: nil))
    #expect(await store.model(for: binding.localRepositoryID)?.metadata.value == saved)
    #expect(await store.refreshMetadata(binding: binding))

    #expect(await store.projectCache(binding: binding, currentQuery: nil))
    let details = await store.model(for: binding.localRepositoryID)?.metadata
    #expect(details?.value == live)
    #expect(details?.source == .runtime)
  }

  @Test(arguments: [false, true], ["sync", "metadata", "current", "list"])
  func cacheRestorationPreservesInFlightResponse(withCache: Bool, acquisition: String) async throws
  {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let runtime = try summary(2, repository: binding.repositoryID)
    let cached = try summary(1, repository: binding.repositoryID)
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in GitHubCachedProjection(value: metadata, freshness: .stale) },
      saveRepository: { _, _ in },
      loadCurrent: { _, _ in GitHubCachedProjection(value: cached, freshness: .stale) },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [cached], freshness: .stale) },
      saveList: { _, _, _ in }, loadUnresolved: { [] }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in })
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer {
      entered.continuation.finish()
      release.continuation.finish()
    }
    let suspendedRead = acquisition == "sync" ? "list" : acquisition
    let waitForRelease: @Sendable (String) async -> Void = { read in
      guard read == suspendedRead else { return }
      entered.continuation.yield(())
      for await _ in release.stream { break }
    }
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          await waitForRelease("metadata")
          return metadata
        },
        current: { _ in
          await waitForRelease("current")
          return runtime
        },
        list: { _ in
          await waitForRelease("list")
          return [runtime]
        }),
      persistence: withCache ? persistence : nil)
    await store.bind(binding)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: .initial, generation: 1)
    let read = Task {
      switch acquisition {
      case "metadata": await store.acquireMetadata(binding: binding)
      case "current": await store.acquireCurrent(binding: binding, query: query)
      case "list": await store.acquireList(binding: binding, query: listQuery)
      default: await store.sync(binding: binding, currentQuery: query)
      }
    }
    for await _ in entered.stream { break }
    #expect(await store.projectCache(binding: binding, currentQuery: query))
    if suspendedRead == "list" {
      #expect(await store.beginListRefresh(binding: binding, query: listQuery) == .inFlight)
    }
    release.continuation.yield(())
    #expect(await read.value)
    let accepted = try #require(await store.model(for: binding.localRepositoryID))
    switch suspendedRead {
    case "metadata":
      #expect(accepted.metadata.value == metadata)
      #expect(accepted.metadata.source == .runtime)
    case "current":
      #expect(accepted.current.value == runtime)
      #expect(accepted.current.source == .runtime)
    default:
      #expect(accepted.lists[.initial]?.value == [runtime])
      #expect(accepted.lists[.initial]?.source == .runtime)
      #expect(accepted.lists[.initial]?.refreshState == .accepted)
    }
  }

  @Test
  func suspendedCacheRestorationCannotOverwriteCompletedCurrentRefresh() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let runtime = try summary(2, repository: binding.repositoryID)
    let cached = try summary(1, repository: binding.repositoryID)
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer {
      entered.continuation.finish()
      release.continuation.finish()
    }
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in
        entered.continuation.yield(())
        for await _ in release.stream { break }
        return GitHubCachedProjection(value: metadata, freshness: .fresh)
      },
      saveRepository: { _, _ in },
      loadCurrent: { _, _ in GitHubCachedProjection(value: cached, freshness: .fresh) },
      saveCurrent: { _, _, _ in }, loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in metadata }, current: { _ in runtime }, list: { _ in [] }),
      persistence: persistence)
    await store.bind(binding)
    let restoration = Task { await store.projectCache(binding: binding, currentQuery: query) }
    for await _ in entered.stream { break }
    #expect(await store.refreshCurrent(binding: binding, query: query))
    release.continuation.yield(())
    #expect(await restoration.value == false)
    let accepted = try #require(await store.model(for: binding.localRepositoryID))
    #expect(accepted.current.value == runtime)
    #expect(accepted.current.source == .runtime)
    #expect(accepted.current.refreshState == .accepted)
  }

  private actor SaveLog {
    var saves: Set<String> = []
    func record(_ save: String) { saves.insert(save) }
  }

  @Test
  func syncPersistsCurrentAndListThatFinishBeforeMetadata() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let runtime = try summary(2, repository: binding.repositoryID)
    let log = SaveLog()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil },
      saveRepository: { _, _ in await log.record("metadata") },
      loadCurrent: { _, _ in nil },
      saveCurrent: { _, _, _ in await log.record("current") },
      loadList: { _, _ in nil },
      saveList: { _, _, _ in await log.record("list") },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          for await _ in release.stream { break }
          return metadata
        },
        current: { _ in runtime }, list: { _ in [runtime] }),
      persistence: persistence)
    await store.bind(binding)
    let sync = Task { await store.sync(binding: binding, currentQuery: query) }
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
      let model = await store.model(for: binding.localRepositoryID)
      if model?.current.refreshState == .accepted, model?.lists[.initial]?.refreshState == .accepted {
        break
      }
      try #require(ContinuousClock.now < deadline, "current and list were never accepted")
      try await Task.sleep(for: .milliseconds(2))
    }
    release.continuation.yield(())
    #expect(await sync.value)
    #expect(await log.saves == ["metadata", "current", "list"])
  }

  /// Without them a relaunch would not know the default branch, nor save the lists it reads.
  @Test
  func savingABindingSavesTheRepositoryDetailsHeldForIt() async throws {
    let binding = try binding(generation: 1)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "dev")
    let log = SaveLog()
    let store = GitHubRepositoryStore(
      persistence: GitHubPersistenceAdapter(
        loadRepository: { _, _ in nil },
        saveRepository: { _, metadata in await log.record(metadata.defaultBranch) },
        loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
        loadList: { _, _ in nil }, saveList: { _, _, _ in },
        loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
        loadBinding: { _ in nil }, saveBinding: { _, _ in await log.record("binding") }))
    await store.bind(binding)
    let token = try #require(await store.beginMetadataRead(binding: binding))
    #expect(await store.acceptMetadata(metadata, for: token, source: .runtime))

    await store.persistBinding(binding)

    #expect(await log.saves == ["binding", "dev"])
  }

  @Test(arguments: [GitHubDataFreshness.fresh, .stale])
  func loneReadsPersistWhenMetadataCameOnlyFromTheCache(freshness: GitHubDataFreshness)
    async throws
  {
    let saves = try await savesOfLoneReads(
      cachedMetadataFrom: "base/repo", freshness: freshness)
    #expect(saves == ["current", "list"])
  }

  @Test
  func loneReadsDoNotPersistOverMetadataOfAnotherRepository() async throws {
    let saves = try await savesOfLoneReads(cachedMetadataFrom: "other/repo", freshness: .fresh)
    #expect(saves.isEmpty)
  }

  private func savesOfLoneReads(
    cachedMetadataFrom repository: String, freshness: GitHubDataFreshness
  ) async throws -> Set<String> {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: .initial, generation: 1)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: repository),
      url: URL(string: "https://github.com/\(repository)")!, defaultBranch: "main")
    let runtime = try summary(2, repository: binding.repositoryID)
    let log = SaveLog()
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in GitHubCachedProjection(value: metadata, freshness: freshness) },
      saveRepository: { _, _ in await log.record("metadata") },
      loadCurrent: { _, _ in nil },
      saveCurrent: { _, _, _ in await log.record("current") },
      loadList: { _, _ in nil },
      saveList: { _, _, _ in await log.record("list") },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in metadata }, current: { _ in runtime }, list: { _ in [runtime] }),
      persistence: persistence)
    await store.bind(binding)
    _ = await store.projectCache(binding: binding, currentQuery: nil)
    #expect(await store.refreshCurrent(binding: binding, query: query))
    #expect(await store.refreshList(binding: binding, query: listQuery))
    return await log.saves
  }

  private func binding(repository: String = "base/repo", generation: Int) throws
    -> GitHubRepositoryBinding
  {
    try GitHubRepositoryBinding(
      localRepositoryID: GitRepositoryID(root: "/tmp/local-repo"),
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: repository),
      contextGeneration: generation)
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

}
