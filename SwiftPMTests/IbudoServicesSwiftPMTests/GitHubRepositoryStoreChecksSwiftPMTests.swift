import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite struct GitHubRepositoryStoreChecksSwiftPMTests {
  @Test
  func syncChecksEveryOpenPullRequestWithoutFailingTheList() async throws {
    let binding = try binding(generation: 1)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    let current = try summary(1, repository: binding.repositoryID)
    let unrelated = try summary(2, repository: binding.repositoryID)
    let checked = PullRequestCheckRecorder(failingID: unrelated.id)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: binding.repositoryID,
      url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in metadata }, current: { _ in current },
        list: { _ in [current, unrelated] },
        checks: { try await checked.read($0) }))
    await store.bind(binding)

    #expect(await store.sync(binding: binding, currentQuery: query))

    let model = await store.model(for: binding.localRepositoryID)
    #expect(model?.current.value == current)
    #expect(
      model?.lists[GitHubPullRequestListSelection(filter: .open)]?.value
        == [unrelated, current])
    #expect(await Set(checked.ids) == [current.id, unrelated.id])
    #expect(model?.checks[current.id]?.refreshState == .accepted)
    #expect(model?.checks[unrelated.id]?.refreshState == .failedRetainingData)
  }

  @Test
  func checksOfAnotherHeadAreRejected() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let checked = PullRequestCheckRecorder(head: "b")
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in pull },
        list: { _ in [pull] }, checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)

    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    let check = await store.model(for: binding.localRepositoryID)?.checks[pull.id]
    #expect(check?.value == nil)
    #expect(check?.lastError == .staleContext)
    #expect(check?.refreshState == .failedRetainingData)
  }

  /// A push from outside the app: the checks read already sees the new head while the held list
  /// still has the old one.
  @Test
  func checksOfANewerHeadAdoptTheMovedPullRequest() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let list = ListBox([pull])
    let checked = PullRequestCheckRecorder(counts: try GitHubCheckCounts(pending: 1))
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows }, checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await list.set([pushed])
    await checked.push(head: "c", counts: try GitHubCheckCounts(pending: 1))
    let selection = GitHubPullRequestListSelection(filter: .open)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)

    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.lists[selection]?.value == [pushed])
    let check = try #require(model.checks[pull.id])
    #expect(check.refreshState == .accepted)
    #expect(check.value?.headObjectID == pushed.headObjectID)
    #expect(check.value?.hasPending == true)
  }

  /// The selected list (Merged here) does not hold the current branch's open pull request.
  @Test
  func checksOfANewerHeadAdoptTheMovedPullRequestHeldOnlyByCurrent() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let current = ListBox([pull])
    let checked = PullRequestCheckRecorder(counts: try GitHubCheckCounts(pending: 1))
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in await current.rows.first }, list: { _ in [] },
        checks: { try await checked.read($0) }))
    await store.bind(binding)
    let selection = GitHubPullRequestListSelection(filter: .merged)
    _ = await store.selectList(selection, for: binding.localRepositoryID)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await current.set([pushed])
    await checked.push(head: "c", counts: try GitHubCheckCounts(pending: 1))
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)

    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.current.value == pushed)
    let check = try #require(model.checks[pull.id])
    #expect(check.refreshState == .accepted)
    #expect(check.value?.headObjectID == pushed.headObjectID)
  }

  /// After a push the current branch can be read again before the list the row comes from.
  @Test
  func checksOfANewerHeadAdoptTheMovedPullRequestWhenOnlyCurrentHasMoved() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let github = ListBox([pull])
    let checked = PullRequestCheckRecorder(counts: try GitHubCheckCounts(pending: 1))
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in await github.rows.first }, list: { _ in await github.rows },
        checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await github.set([pushed])
    await checked.push(head: "c", counts: try GitHubCheckCounts(pass: 1))
    #expect(await store.refreshCurrent(binding: binding, query: query))
    #expect(await store.refreshUnsettledChecks(binding: binding, selection: .initial))

    let model = try #require(await store.model(for: binding.localRepositoryID))
    let row = try #require(model.lists[.initial]?.value?.first)
    #expect(row == pushed)
    #expect(model.checks(for: row)?.overallStatus == .passing)
  }

  @Test
  func headChangeDropsHeldChecksAndBumpsGeneration() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let list = ListBox([pull])
    let checked = PullRequestCheckRecorder()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows }, checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    let before = try #require(await store.model(for: binding.localRepositoryID)?.checks[pull.id])
    #expect(before.value?.headObjectID == pull.headObjectID)

    await list.set([pushed])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    #expect(await store.refreshList(binding: binding, query: listQuery))

    let after = try #require(await store.model(for: binding.localRepositoryID)?.checks[pull.id])
    #expect(after.value == nil)
    #expect(after.generation > before.generation)
  }

  @Test
  func refreshUnsettledChecksReadsOnlyPendingOrMissing() async throws {
    let binding = try binding(generation: 1)
    let settled = try summary(1, repository: binding.repositoryID)
    let pending = try summary(2, repository: binding.repositoryID)
    let fresh = try summary(3, repository: binding.repositoryID)
    let list = ListBox([settled, pending])
    let checked = PullRequestCheckRecorder()
    let pendingChecks = PullRequestCheckRecorder(counts: try GitHubCheckCounts(pending: 1))
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows },
        checks: { id in
          id == pending.id ? try await pendingChecks.read(id) : try await checked.read(id)
        }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    #expect(await checked.ids == [settled.id])
    #expect(await pendingChecks.ids == [pending.id])

    await list.set([settled, pending, fresh])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    #expect(await store.refreshList(binding: binding, query: listQuery))
    #expect(await store.refreshUnsettledChecks(binding: binding, selection: selection))

    #expect(await checked.ids == [settled.id, fresh.id])
    #expect(await pendingChecks.ids == [pending.id, pending.id])
  }

  @Test
  func checksThatArriveWhileAnotherListIsSelectedAreKept() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let gate = ReadGate()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { $0.selection == .initial ? [pull] : [] },
        checks: { _ in
          await gate.pass()
          return GitHubCheckSummary(
            counts: try GitHubCheckCounts(pass: 1), headObjectID: pull.headObjectID)
        }))
    await store.bind(binding)
    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    #expect(await store.refreshList(binding: binding, query: query))
    async let read = store.refreshOpenChecks(binding: binding, selection: .initial)
    await gate.waitUntilReached()

    await store.selectFilter(.closed, for: binding.localRepositoryID)
    gate.open()
    #expect(await read)
    await store.selectFilter(.open, for: binding.localRepositoryID)

    let check = await store.model(for: binding.localRepositoryID)?.checks[pull.id]
    #expect(check?.refreshState == .accepted)
    #expect(check?.value?.overallStatus == .passing)
  }

  @Test
  func aRebindDuringAChecksReadLeavesTheListToBeReadAgain() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let gate = ReadGate()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in [pull] },
        checks: { _ in
          await gate.pass()
          return GitHubCheckSummary(
            counts: try GitHubCheckCounts(pass: 1), headObjectID: pull.headObjectID)
        }))
    await store.bind(binding)
    let query = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .open, generation: 1)
    #expect(await store.refreshList(binding: binding, query: query))
    #expect(
      await store.model(for: binding.localRepositoryID)?.lists[.initial]?.hasEndedRead == true)
    async let read = store.refreshOpenChecks(binding: binding, selection: .initial)
    await gate.waitUntilReached()

    await store.bind(try self.binding(generation: 2))
    gate.open()
    #expect(await read == false)

    let list = await store.model(for: binding.localRepositoryID)?.lists[.initial]
    #expect(list?.value == [pull])
    #expect(list?.hasEndedRead == false)
  }

  @Test
  func freshHeadWithoutChecksIsUnsettledOnlyInsideTheGraceWindow() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let list = ListBox([pull])
    let checked = PullRequestCheckRecorder(
      head: "c", counts: try GitHubCheckCounts())
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows }, checks: { try await checked.read($0) }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    await list.set([pushed])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    _ = await store.refreshList(binding: binding, query: listQuery)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    let reads = await checked.ids.count

    clock.advance(60)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    #expect(await checked.ids.count == reads + 1)
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: clock.now) == [pull.id])

    clock.advance(61)
    #expect(model.unsettledPullRequestIDs(now: clock.now).isEmpty)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    #expect(await checked.ids.count == reads + 1)
  }

  @Test
  func checksSurviveAStaleHeadLeavingTheHeldSet() async throws {
    let binding = try binding(generation: 1)
    let stale = try summary(1, repository: binding.repositoryID, head: "a")
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let current = ListBox([stale])
    let checked = PullRequestCheckRecorder(head: "c")
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in await current.rows.first }, list: { _ in [pushed] },
        checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    let held = try #require(await store.model(for: binding.localRepositoryID))
    #expect(held.checks[pushed.id]?.value?.headObjectID == pushed.headObjectID)

    await current.set([pushed])
    #expect(await store.refreshCurrent(binding: binding, query: query))
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.checks[pushed.id]?.value?.headObjectID == pushed.headObjectID)
  }

  @Test
  func anOlderListCopyDoesNotBlankNewerChecks() async throws {
    let binding = try binding(generation: 1)
    let older = try summary(1, repository: binding.repositoryID, head: "a")
    let pushed = try summary(1, repository: binding.repositoryID, head: "c")
    let checked = PullRequestCheckRecorder(head: "c")
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in [pushed] }, checks: { try await checked.read($0) }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    let all = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, filter: .all, generation: 1)
    let token = try #require(await store.beginListRead(binding: binding, query: all))
    #expect(await store.acceptList([older], for: token, source: .cache(.stale)))

    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.checks[pushed.id]?.value?.headObjectID == pushed.headObjectID)
    #expect(model.checks(for: pushed) != nil)
    #expect(model.checks(for: older) == nil)
  }

  @Test
  func savedChecksReturnOnlyForAMatchingHead() async throws {
    let binding = try binding(generation: 1)
    let matching = try summary(1, repository: binding.repositoryID, head: "a")
    let moved = try summary(2, repository: binding.repositoryID, head: "c")
    let saved = [matching.id, moved.id].reduce(into: [:]) {
      $0[$1] = GitHubCheckSummary(
        counts: try! GitHubCheckCounts(pass: 1), headObjectID: matching.headObjectID)
    }
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [matching, moved], freshness: .stale) },
      saveList: { _, _, _ in }, loadChecks: { _, _ in saved },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(persistence: persistence)
    await store.bind(binding)

    #expect(await store.projectCache(binding: binding, currentQuery: nil))

    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.checks(for: matching)?.overallStatus == .passing)
    #expect(model.checks[moved.id]?.value == nil)
  }

  @Test
  func anUnknownMergeStateSettlesAfterTheWindowHoweverOftenItIsRead() async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in [pull] },
        checks: { _ in
          GitHubCheckSummary(
            counts: try GitHubCheckCounts(pass: 1), headObjectID: pull.headObjectID,
            mergeState: .unknown)
        }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    clock.advance(60)
    #expect(
      await store.refreshOpenChecks(
        binding: binding, selection: GitHubPullRequestListSelection(filter: .open)))
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: clock.now) == [pull.id])

    clock.advance(61)
    #expect(model.unsettledPullRequestIDs(now: clock.now).isEmpty)
  }

  @Test(
    "a row without checks is read again only after a failure that can pass by itself",
    arguments: [
      (GitHubServiceError.unreachable as any Error, true),
      // A forwarded workspace loses its server.
      (ServerServiceError.disconnected, true),
      (GitHubServiceError.authenticationRequired(candidateHost: "github.com"), false),
    ])
  func failedFirstRead(failure: any Error, isReadAgain: Bool) async throws {
    let binding = try binding(generation: 1)
    let pull = try summary(1, repository: binding.repositoryID)
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in [pull] }, checks: { _ in throw failure }))
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: Date()) == (isReadAgain ? [pull.id] : []))
  }

  @Test
  func onlyAPullRequestCreatedAfterTheFirstLoadAwaitsChecks() async throws {
    let binding = try binding(generation: 1)
    let first = try summary(1, repository: binding.repositoryID, head: "b")
    let created = try summary(2, repository: binding.repositoryID, head: "d")
    let list = ListBox([first])
    let firstChecks = PullRequestCheckRecorder(head: "b", counts: try GitHubCheckCounts())
    let createdChecks = PullRequestCheckRecorder(head: "d", counts: try GitHubCheckCounts())
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows },
        checks: { id in
          id == created.id ? try await createdChecks.read(id) : try await firstChecks.read(id)
        }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    let loaded = try #require(await store.model(for: binding.localRepositoryID))
    #expect(loaded.unsettledPullRequestIDs(now: clock.now).isEmpty)

    await list.set([first, created])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    _ = await store.refreshList(binding: binding, query: listQuery)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: clock.now) == [created.id])
  }

  @Test
  func aPullRequestCreatedWhereNoneWereOpenAwaitsChecks() async throws {
    let binding = try binding(generation: 1)
    let created = try summary(2, repository: binding.repositoryID, head: "d")
    let list = ListBox([])
    let createdChecks = PullRequestCheckRecorder(head: "d", counts: try GitHubCheckCounts())
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows }, checks: { id in try await createdChecks.read(id) }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await list.set([created])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    _ = await store.refreshList(binding: binding, query: listQuery)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: clock.now) == [created.id])
  }

  /// It was open all along; only the checkout moved to its branch.
  @Test
  func thePullRequestOfABranchJustSwitchedToAwaitsNoChecks() async throws {
    let binding = try binding(generation: 1)
    let switchedTo = try summary(2, repository: binding.repositoryID, head: "d")
    let current = ListBox([])
    let checks = PullRequestCheckRecorder(head: "d", counts: try GitHubCheckCounts())
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout },
        current: { _ in await current.rows.first }, list: { _ in [] },
        checks: { id in try await checks.read(id) }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await store.invalidateCurrent(localRepositoryID: binding.localRepositoryID)
    await current.set([switchedTo])
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.current.value == switchedTo)
    #expect(model.unsettledPullRequestIDs(now: clock.now).isEmpty)
  }

  /// The in-app create marks the projections for a re-read before it reloads them.
  @Test
  func aPullRequestCreatedInAppAwaitsChecksAfterTheMutationInvalidation() async throws {
    let binding = try binding(generation: 1)
    let created = try summary(2, repository: binding.repositoryID, head: "d")
    let list = ListBox([])
    let createdChecks = PullRequestCheckRecorder(head: "d", counts: try GitHubCheckCounts())
    let clock = TestClock()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubServiceError.timeout }, current: { _ in nil },
        list: { _ in await list.rows }, checks: { id in try await createdChecks.read(id) }),
      now: { clock.now })
    await store.bind(binding)
    let query = try currentQuery(repository: binding.repositoryID, generation: 1)
    _ = await store.syncCurrentAndList(binding: binding, currentQuery: query)

    await store.invalidateMutationProjections(binding: binding, pullRequestID: nil)
    await list.set([created])
    let selection = GitHubPullRequestListSelection(filter: .open)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: binding.repositoryID, selection: selection, generation: 1)
    _ = await store.refreshList(binding: binding, query: listQuery)
    _ = await store.refreshUnsettledChecks(binding: binding, selection: selection)
    let model = try #require(await store.model(for: binding.localRepositoryID))
    #expect(model.unsettledPullRequestIDs(now: clock.now) == [created.id])
  }

  private func binding(generation: Int) throws -> GitHubRepositoryBinding {
    try GitHubRepositoryBinding(
      localRepositoryID: GitRepositoryID(root: "/tmp/local-repo"),
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo"),
      contextGeneration: generation)
  }

  private func currentQuery(repository: GitHubRepositoryID, generation: Int) throws
    -> GitHubCurrentBranchQueryIdentity
  {
    let object = try GitObjectID(String(repeating: "a", count: 40))
    return try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/topic", localHeadObjectID: object,
      head: GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: "refs/heads/topic", objectID: object),
      generation: generation)
  }

  private func summary(_ number: Int, repository: GitHubRepositoryID, head: Character = "a") throws
    -> GitHubPullRequestSummary
  {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "PR \(number)",
      state: .open,
      isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: GitObjectID(String(repeating: head, count: 40)), headRepositoryID: repository,
      crossRepository: .no, mergeability: .mergeable,
      url: URL(string: "https://\(repository.host)/\(repository.nameWithOwner)/pull/\(number)")!,
      updatedAt: Date())
  }
}

private actor PullRequestCheckRecorder {
  let failingID: GitHubPullRequestID?
  private(set) var ids: [GitHubPullRequestID] = []
  private var head: GitObjectID
  private var counts: GitHubCheckCounts

  init(
    failingID: GitHubPullRequestID? = nil, head: Character = "a",
    counts: GitHubCheckCounts = try! GitHubCheckCounts(pass: 1)
  ) {
    self.failingID = failingID
    self.head = try! GitObjectID(String(repeating: head, count: 40))
    self.counts = counts
  }

  func push(head: Character, counts: GitHubCheckCounts) {
    self.head = try! GitObjectID(String(repeating: head, count: 40))
    self.counts = counts
  }

  func read(_ id: GitHubPullRequestID) throws -> GitHubCheckSummary {
    ids.append(id)
    if id == failingID { throw GitHubServiceError.timeout }
    return GitHubCheckSummary(counts: counts, headObjectID: head)
  }
}

/// Holds one read until the test lets it finish.
private struct ReadGate: Sendable {
  private let reached = AsyncStream.makeStream(of: Void.self)
  private let released = AsyncStream.makeStream(of: Void.self)

  func pass() async {
    reached.continuation.yield()
    for await _ in released.stream { break }
  }

  func waitUntilReached() async {
    for await _ in reached.stream { break }
  }

  func open() { released.continuation.yield() }
}

private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var date = Date(timeIntervalSince1970: 1_000_000)
  var now: Date { lock.withLock { date } }
  func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

private actor ListBox {
  private(set) var rows: [GitHubPullRequestSummary]
  init(_ rows: [GitHubPullRequestSummary]) { self.rows = rows }
  func set(_ rows: [GitHubPullRequestSummary]) { self.rows = rows }
}
