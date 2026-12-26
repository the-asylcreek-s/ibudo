import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubRepositoryStoreBatchSwiftPMTests")
struct GitHubRepositoryStoreBatchSwiftPMTests {
  private let repository = try! GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")

  @Test func batchedChecksAreOneReadWithPerPullRequestOutcomes() async throws {
    let binding = try binding()
    let rows = try (1...3).map { try summary($0) }
    let calls = BatchCalls(failing: rows[1].id)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in try Self.metadata(binding) }, current: { _ in nil },
        list: { _ in rows },
        checks: { _ in throw GitHubServiceError.malformedOutput },
        checksBatch: { await calls.read($0) }))
    await store.bind(binding)
    let query = try currentQuery()

    #expect(await store.sync(binding: binding, currentQuery: query))

    #expect(await calls.batches.count == 1)
    #expect(await Set(calls.batches[0]) == Set(rows.map(\.id)))
    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.checks[rows[0].id]?.refreshState == .accepted)
    #expect(model?.checks[rows[0].id]?.value?.headObjectID == rows[0].headObjectID)
    #expect(model?.checks[rows[1].id]?.refreshState == .failedRetainingData)
    #expect(model?.checks[rows[1].id]?.lastError == .timeout)
    #expect(model?.checks[rows[2].id]?.refreshState == .accepted)
  }

  @Test func replacingAPullRequestKeepsEveryOtherFact() async throws {
    let binding = try binding()
    let stale = try summary(1)
    let other = try summary(2)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in try Self.metadata(binding) }, current: { _ in stale },
        list: { _ in [stale, other] }))
    await store.bind(binding)
    #expect(await store.sync(binding: binding, currentQuery: try currentQuery()))
    let before = try #require(await store.model(for: binding.localRepositoryID))

    let live = try summary(1, title: "Renamed")
    #expect(await store.replacePullRequest(live, binding: binding))

    let model = try #require(await store.model(for: binding.localRepositoryID))
    let selection = GitHubPullRequestListSelection(filter: .open)
    #expect(model.lists[selection]?.value == [other, live])
    #expect(model.current.value == .some(live))
    #expect(model.lists[selection]?.refreshState == before.lists[selection]?.refreshState)
    #expect(model.lists[selection]?.freshness == before.lists[selection]?.freshness)
    #expect(model.current.generation == before.current.generation)

    #expect(await store.replacePullRequest(try summary(9), binding: binding) == false)
  }

  @Test func rowsAreListedByLastUpdateThenNumber() async throws {
    let binding = try binding()
    let read = [
      try summary(1, updated: 20), try summary(2, updated: 10), try summary(3, updated: 20),
      try summary(4, updated: 30),
    ]
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in try Self.metadata(binding) }, current: { _ in nil }, list: { _ in read }))
    await store.bind(binding)
    #expect(await store.sync(binding: binding, currentQuery: try currentQuery()))
    func numbers() async -> [Int]? {
      await store.model(for: binding.localRepositoryID)?.lists[.initial]?.value?.map(\.id.number)
    }
    #expect(await numbers() == [4, 3, 1, 2])

    #expect(await store.replacePullRequest(try summary(2, updated: 40), binding: binding))
    #expect(await numbers() == [2, 4, 3, 1])
  }

  private func binding() throws -> GitHubRepositoryBinding {
    try GitHubRepositoryBinding(
      localRepositoryID: GitRepositoryID(root: "/tmp/local-repo"), repositoryID: repository,
      contextGeneration: 1)
  }

  private static func metadata(_ binding: GitHubRepositoryBinding) throws
    -> GitHubRepositoryMetadata
  {
    try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID, url: URL(string: "https://github.com/base/repo")!,
      defaultBranch: "main")
  }

  private func currentQuery() throws -> GitHubCurrentBranchQueryIdentity {
    let object = try GitObjectID(String(repeating: "a", count: 40))
    return try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/topic", localHeadObjectID: object,
      head: GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: "refs/heads/topic", objectID: object),
      generation: 1)
  }

  private func summary(
    _ number: Int, title: String? = nil, updated: TimeInterval = 0
  ) throws -> GitHubPullRequestSummary {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number),
      title: title ?? "PR \(number)", state: .open, isDraft: false, baseRefName: "main",
      headRefName: "topic", headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      url: URL(string: "https://github.com/base/repo/pull/\(number)")!,
      updatedAt: Date(timeIntervalSince1970: updated))
  }
}

private actor BatchCalls {
  private(set) var batches: [[GitHubPullRequestID]] = []
  let failing: GitHubPullRequestID

  init(failing: GitHubPullRequestID) { self.failing = failing }

  func read(_ ids: [GitHubPullRequestID]) -> GitHubCheckBatchResults {
    batches.append(ids)
    var results: GitHubCheckBatchResults = [:]
    for id in ids {
      results[id] =
        id == failing
        ? .failure(GitHubServiceError.timeout)
        : .success(
          try! GitHubCheckSummary(
            wireBuckets: ["pass"], headObjectID: GitObjectID(String(repeating: "a", count: 40))))
    }
    return results
  }
}
