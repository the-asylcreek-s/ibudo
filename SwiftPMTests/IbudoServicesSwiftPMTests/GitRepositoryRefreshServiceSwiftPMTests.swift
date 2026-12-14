import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Testing

@Suite("GitRepositoryRefreshServiceSwiftPMTests", .serialized)
struct GitRepositoryRefreshServiceSwiftPMTests {
  @Test(arguments: [
    Data("? incomplete".utf8),
    Data("? broken-utf8-".utf8) + Data([0xE2]),
    Data((
      "2 R. N... 100644 100644 100644 1111111111111111111111111111111111111111 "
        + "1111111111111111111111111111111111111111 R100 new.txt\0old"
    ).utf8),
  ])
  func truncatedStatusDropsPartialRecords(tail: Data) async throws {
    let runner = FixedGitCommandRunner(result: GitCommandResult(
      stdout: Data("? complete.txt\0".utf8) + tail, stderr: Data(), exitCode: 0,
      commandSummary: "git status", stdoutTruncated: true))
    let service = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let outcome = await service.refresh(repoRoot: "/repo", slices: [.workingTree])
    let workingTree = try #require(outcome.snapshot?.workingTree)

    #expect(workingTree.isTruncated)
    #expect(workingTree.changedFiles.map(\.path) == ["complete.txt"])
  }

  @Test
  func cancelledOwnershipBeforeServiceEntryDoesNotStartGitRead() async {
    let store = GitRepositoryStore()
    let runner = CountingGitCommandRunner()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)
    let lease = GitRefreshOwnershipLease()
    lease.cancel()
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: GitRepositoryID(root: "/repo"), generation: 1),
      requestedSlices: [.workingTree],
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.workingTree], triggers: [.manual], requestCount: 1),
      consumerReceipts: [],
      createdAt: Date(timeIntervalSince1970: 1),
      ownershipLease: lease
    )

    let outcome = await service.refresh(request: request)

    #expect(outcome.error?.code == .cancelled)
    #expect(await runner.count == 0)
    #expect(await store.model(for: "/repo") == nil)
  }

  @Test
  func ownershipCancellationAtStoreAcceptanceRejectsDisjointLateSuccess() async throws {
    let store = GitRepositoryStore()
    let history = await store.beginRefresh(repoRoot: "/repo", slices: [.history])
    _ = await store.completeRefresh(
      request: history,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: "/repo"),
          displayName: "repo",
          availability: GitRepositoryAvailability(state: .available)
        )
      ),
      slices: [.history]
    )
    await store.invalidate(slices: [.stash], repoRoot: "/repo")
    let acceptance = RefreshAcceptanceGate()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: FixedGitCommandRunner(result: .succeeded(stdout: Data(), stderr: Data())),
      beforeStoreAcceptance: acceptance.wait
    )
    let lease = GitRefreshOwnershipLease()
    let request = GitCoalescedRefreshRequest(
      acquisition: GitRepositoryRefreshAcquisitionIdentity(
        repositoryID: GitRepositoryID(root: "/repo"), generation: 1),
      requestedSlices: [.workingTree],
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.workingTree], triggers: [.manual], requestCount: 1),
      consumerReceipts: [],
      createdAt: Date(timeIntervalSince1970: 1),
      ownershipLease: lease
    )
    let refresh = Task { await service.refresh(request: request) }
    await acceptance.waitUntilEntered()

    lease.cancel()
    await acceptance.release()
    let outcome = await refresh.value
    let model = try #require(await store.model(for: "/repo"))

    #expect(outcome.error?.code == .cancelled)
    #expect(model.workingTreeRefresh.hasSuccessfulValue == false)
    #expect(model.historyRefresh.hasSuccessfulValue)
    #expect(model.invalidatedSlices == [.stash])
  }

  @Test
  func cancelledRefreshRejectsLateSuccessFromCancellationInsensitiveRunner() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = ControlledRefreshRunner()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)

    let refresh = Task {
      await service.refresh(repoRoot: repo.root.path, slices: [.workingTree])
    }
    await runner.waitForRequestCount(1)
    refresh.cancel()
    await runner.complete(at: 0)
    let outcome = await refresh.value

    #expect(outcome.error?.code == .cancelled)
    #expect(await store.model(for: repo.root.path)?.workingTreeRefresh.hasSuccessfulValue == false)
  }

  @Test
  func concurrentSameRepositoryRefreshesReturnCurrentSuccessfulTruth() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = ControlledRefreshRunner()
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let first = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(1)
    let second = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(2)
    await runner.complete(at: 1)
    let secondOutcome = await second.value
    await runner.complete(at: 0)
    let firstOutcome = await first.value

    #expect(firstOutcome.error == nil)
    #expect(secondOutcome.error == nil)
    #expect(firstOutcome.snapshot == secondOutcome.snapshot)
    #expect(firstOutcome.snapshot?.availability.state == .available)
  }

  @Test
  func supersededRefreshWaitsForNewerSuccessfulTruthWhenItCompletesFirst() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = ControlledRefreshRunner()
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let first = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(1)
    let second = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(2)
    await runner.complete(at: 0)
    await runner.complete(at: 1)
    let firstOutcome = await first.value
    let secondOutcome = await second.value

    #expect(firstOutcome.error == nil)
    #expect(secondOutcome.error == nil)
    #expect(firstOutcome.snapshot == secondOutcome.snapshot)
    #expect(firstOutcome.snapshot?.availability.state == .available)
  }

  @Test
  func seededSnapshotDoesNotResolveSupersededRefreshBeforeNewerSuccess() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let seed = await store.beginRefresh(repoRoot: repo.root.path, slices: [.workingTree])
    _ = await store.completeRefresh(
      request: seed,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: seed.repoRoot), displayName: "seed",
          availability: GitRepositoryAvailability(state: .available))),
      slices: [.workingTree])
    let runner = ControlledRefreshRunner()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)
    let completion = RefreshCompletionProbe()

    let first = Task {
      let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.workingTree])
      await completion.recordFirst()
      return outcome
    }
    await runner.waitForRequestCount(1)
    let second = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(2)
    await runner.complete(at: 0)
    for _ in 0..<50 { await Task.yield() }
    #expect(await completion.firstCompleted == false)

    await runner.complete(at: 1)
    let firstOutcome = await first.value
    let secondOutcome = await second.value
    #expect(firstOutcome.error == nil)
    #expect(firstOutcome.snapshot == secondOutcome.snapshot)
  }

  @Test
  func seededSnapshotDoesNotConvertNewerRefreshFailureIntoSuccess() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let seed = await store.beginRefresh(repoRoot: repo.root.path, slices: [.workingTree])
    _ = await store.completeRefresh(
      request: seed,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: seed.repoRoot), displayName: "seed",
          availability: GitRepositoryAvailability(state: .available))),
      slices: [.workingTree])
    let runner = ControlledRefreshRunner()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)

    let first = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(1)
    let second = Task { await service.refresh(repoRoot: repo.root.path, slices: [.workingTree]) }
    await runner.waitForRequestCount(2)
    await runner.complete(at: 0)
    await runner.fail(at: 1)
    let firstOutcome = await first.value
    let secondOutcome = await second.value

    #expect(firstOutcome.error?.code == .staleResult)
    #expect(secondOutcome.error != nil)
  }

  @Test
  func workingTreeRefreshDoesNotReadHistoryOrStash() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "modified\n")
    let runner = RecordingGitCommandRunner()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.workingTree])

    let snapshot = try #require(outcome.snapshot)
    let requests = await runner.requests
    #expect(requests.map { $0.arguments.first } == ["status"])
    #expect(snapshot.workingTree.hasUnstagedChanges)
    #expect(snapshot.recentHistory.isEmpty)
    #expect(snapshot.stashes.isEmpty)
  }

  @Test
  func workingTreeRefreshPreservesCachedHistoryAndStash() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "stashed\n")
    try repo.git(["stash", "push", "-m", "cached stash"])
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)
    let initial = await service.refresh(repoRoot: repo.root.path)
    let cachedHistory = try #require(initial.snapshot?.recentHistory)
    let cachedStashes = try #require(initial.snapshot?.stashes)
    try repo.write("tracked.txt", "modified\n")

    let refreshed = await service.refresh(repoRoot: repo.root.path, slices: [.workingTree])

    let snapshot = try #require(refreshed.snapshot)
    #expect(snapshot.workingTree.hasUnstagedChanges)
    #expect(snapshot.recentHistory == cachedHistory)
    #expect(snapshot.stashes == cachedStashes)
  }

  @Test
  func branchRefreshUsesForEachRefWithoutFetchingAndPublishesCachedRefs() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "feature/nested"])
    try repo.git(["remote", "add", "origin", "https://example.invalid/repo.git"])
    try repo.git(["update-ref", "refs/remotes/origin/feature/nested", "HEAD"])
    let runner = RecordingGitCommandRunner()
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(),
      commandRunner: runner
    )

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.branch])

    let branches = try #require(outcome.snapshot?.branches)
    let requests = await runner.requests
    let request = try #require(requests.first { $0.arguments.first == "for-each-ref" })
    #expect(requests.map { $0.arguments.first }.sorted(by: { ($0 ?? "") < ($1 ?? "") }) == ["for-each-ref", "log", "remote"])
    #expect(requests.contains { $0.arguments == ["remote"] })
    #expect(request.arguments.first == "for-each-ref")
    #expect(request.arguments.contains("--format=\(GitParseFormat.branchRefreshForEachRefFormat)"))
    #expect(request.arguments.suffix(2) == ["refs/heads", "refs/remotes"])
    #expect(requests.flatMap(\.arguments).allSatisfy { $0.contains("fetch") == false })
    #expect(branches.map(\.fullRefName).contains("refs/heads/feature/nested"))
    #expect(branches.map(\.fullRefName).contains("refs/remotes/origin/feature/nested"))
    #expect(branches.first { $0.fullRefName == "refs/heads/main" }?.isCurrent == true)
  }

  @Test
  func branchRefreshResolvesSlashContainingConfiguredRemoteIdentity() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["remote", "add", "team/origin", "https://example.invalid/repo.git"])
    try repo.git(["update-ref", "refs/remotes/team/origin/feature", "HEAD"])
    let service = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.branch])

    let branch = try #require(
      outcome.snapshot?.branches.first {
        $0.fullRefName == "refs/remotes/team/origin/feature"
      })
    #expect(branch.remoteName == "team/origin")
    #expect(branch.localName == "feature")
  }

  @Test
  func branchRefreshPreservesControlCharactersInWorktreePath() async throws {
    let path =
      "/worktrees/control\(GitParseFormat.fieldSeparator)"
      + "\(GitParseFormat.recordSeparator)\nrefs/heads/not-a-record"
    let fields = [
      "refs/heads/main", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "*", "", path, "",
    ]
    let runner = BranchRefreshFixtureGitCommandRunner(
      branchOutput: Data((fields.joined(separator: "\0") + "\0\n").utf8))
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(),
      commandRunner: runner
    )

    let outcome = await service.refresh(repoRoot: "/repo", slices: [.branch])

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.branches.count == 1)
    #expect(outcome.snapshot?.branches[0].checkedOutWorktreePath == path)
  }

  @Test
  func branchFailureRetainsAcceptedRowsWhileWorkingTreeStillSucceeds() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "retained"])
    let store = GitRepositoryStore()
    let initialService = GitRepositoryRefreshService(repositoryStore: store)
    let initial = await initialService.refresh(repoRoot: repo.root.path, slices: [.branch])
    let retainedBranches = try #require(initial.snapshot?.branches)
    try repo.write("tracked.txt", "modified\n")
    let failingService = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: SelectiveFailureGitCommandRunner(failingCommand: "for-each-ref")
    )

    let outcome = await failingService.refresh(
      repoRoot: repo.root.path,
      slices: [.branch, .workingTree]
    )

    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error?.operationFamily == .branch)
    #expect(outcome.successfulSlices == [.workingTree])
    #expect(model.currentSnapshot.branches == retainedBranches)
    #expect(model.currentSnapshot.workingTree.hasUnstagedChanges)
    #expect(model.refreshState(for: .branch).state == .failed)
    #expect(model.workingTreeRefresh.state == .idle)
  }

  @Test
  func statusFailureDoesNotFabricateCurrentBranchFromAcceptedBranchRows() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: MalformedStatusGitCommandRunner()
    )

    let outcome = await service.refresh(
      repoRoot: repo.root.path,
      slices: [.branch, .workingTree]
    )

    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error?.operationFamily == .status)
    #expect(!outcome.successfulSlices.contains(.workingTree))
    #expect(model.currentSnapshot.branches.contains { $0.isCurrent })
    #expect(model.currentSnapshot.branch.currentName == "main")
    #expect(model.refreshState(for: .branch).hasSuccessfulValue)
    #expect(model.workingTreeRefresh.hasSuccessfulValue == false)
  }

  @Test
  func historyFailureKeepsPublishedWorkingTreeSuccess() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "modified\n")
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: SelectiveFailureGitCommandRunner(failingCommand: "log")
    )

    let outcome = await service.refresh(
      repoRoot: repo.root.path,
      slices: [.workingTree, .history]
    )

    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error?.operationFamily == .history)
    #expect(outcome.successfulSlices == [.workingTree])
    #expect(model.currentSnapshot.workingTree.hasUnstagedChanges)
    #expect(model.workingTreeRefresh.hasSuccessfulValue)
    #expect(model.workingTreeRefresh.state == .idle)
    #expect(model.historyRefresh.hasSuccessfulValue == false)
    #expect(model.historyRefresh.state == .failed)
  }

  @Test
  func refreshReadsRealRepositoryIntoStoreSnapshot() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "stashed\n")
    try repo.git(["stash", "push", "-m", "service stash"])
    try repo.write("tracked.txt", "modified\n")
    try repo.write("untracked.txt", "new\n")
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)

    let outcome = await service.refresh(repoRoot: repo.root.path)

    let snapshot = try #require(outcome.snapshot)
    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error == nil)
    #expect(snapshot.repositoryID.root == repo.canonicalRoot)
    #expect(snapshot.branch.currentName == "main")
    #expect(snapshot.workingTree.hasUnstagedChanges)
    #expect(snapshot.workingTree.hasUntrackedChanges)
    #expect(
      snapshot.workingTree.changedFiles.contains {
        $0.path == "tracked.txt" && $0.bucket == .unstaged
      })
    #expect(
      snapshot.workingTree.changedFiles.contains {
        $0.path == "untracked.txt" && $0.bucket == .untracked
      })
    #expect(snapshot.recentHistory.count == 1)
    #expect(snapshot.recentHistory.first?.subject == "Initial commit")
    #expect(snapshot.stashes.count == 1)
    #expect(snapshot.stashes.first?.subject.contains("service stash") == true)
    #expect(snapshot.cacheFreshness != nil)
    #expect(snapshot.pendingOperations.isEmpty)
    #expect(model.currentSnapshot == snapshot)
    #expect(model.lastKnownGoodSnapshot == snapshot)
    #expect(model.lastError == nil)
    #expect(model.pendingRefreshes.isEmpty)
    #expect(model.repoRoot == repo.canonicalRoot)
  }

  @Test
  func historyAndStashRefreshKeepConfiguredBounds() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "second\n")
    try repo.git(["commit", "-am", "second"])
    try repo.write("tracked.txt", "older stash\n")
    try repo.git(["stash", "push", "-m", "older"])
    try repo.write("tracked.txt", "newer stash\n")
    try repo.git(["stash", "push", "-m", "newer"])
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(),
      maxHistoryCount: 1,
      maxStashCount: 1
    )

    let outcome = await service.refresh(
      repoRoot: repo.root.path,
      slices: [.history, .stash]
    )

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.recentHistory.count == 1)
    #expect(outcome.snapshot?.stashes.count == 1)
    #expect(outcome.snapshot?.stashes.first?.ref == "stash@{0}")
  }

  @Test(arguments: [
    (
      GitRepositoryRefreshSlice.history,
      [
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "Ada", "",
        "2026-07-06T10:11:12Z", "subject",
      ],
      "git_history_output_truncated"
    ),
    (
      GitRepositoryRefreshSlice.stash,
      ["stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "subject", ""],
      "git_stash_output_truncated"
    ),
    (
      GitRepositoryRefreshSlice.branch,
      [
        "refs/heads/main", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "*", "", "",
      ],
      "git_branch_output_truncated"
    ),
  ])
  func truncatedMetadataReadRejectsParseablePrefix(
    slice: GitRepositoryRefreshSlice,
    fields: [String],
    diagnosticCode: String
  ) async {
    let output = Data((fields.joined(separator: "\0") + "\0").utf8)
    let runner = FixedGitCommandRunner(
      result: GitCommandResult(
        stdout: output,
        stderr: Data(),
        exitCode: 0,
        commandSummary: "git",
        stdoutTruncated: true
      )
    )
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: runner
    )

    let outcome = await service.refresh(repoRoot: "/repo", slices: [slice])

    #expect(outcome.error?.code == .parseFailed)
    #expect(outcome.error?.diagnosticCode == diagnosticCode)
    #expect(await store.model(for: "/repo")?.currentSnapshot.recentHistory.isEmpty == true)
    #expect(await store.model(for: "/repo")?.currentSnapshot.stashes.isEmpty == true)
    #expect(await store.model(for: "/repo")?.currentSnapshot.branches.isEmpty == true)
  }

  @Test
  func refreshReadsInitializedRepositoryWithNoCommitsAsAvailableEmptyHistory() async throws {
    let repo = try RefreshTemporaryGitRepository(commitInitial: false)
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: SynchronousGitCommandRunner()
    )

    let outcome = await service.refresh(repoRoot: repo.root.path)

    let snapshot = try #require(outcome.snapshot)
    let model = try #require(await store.model(for: repo.root.path))
    #expect(outcome.error == nil)
    #expect(snapshot.repositoryID.root == repo.canonicalRoot)
    #expect(snapshot.availability == GitRepositoryAvailability(state: .available))
    #expect(snapshot.branch.currentName == "main")
    #expect(snapshot.branches.isEmpty)
    #expect(snapshot.workingTree == GitWorkingTreeSnapshot())
    #expect(snapshot.recentHistory.isEmpty)
    #expect(snapshot.stashes.isEmpty)
    #expect(snapshot.cacheFreshness != nil)
    #expect(model.currentSnapshot == snapshot)
    #expect(model.lastKnownGoodSnapshot == snapshot)
    #expect(model.lastError == nil)
    #expect(model.refreshState(for: .branch).hasSuccessfulValue)
  }

  @Test
  func
    refreshAfterRepositoryPathDisappearsMarksCurrentSnapshotUnavailableAndPreservesLastKnownGood()
    async throws
  {
    let repo = try RefreshTemporaryGitRepository()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)
    let goodOutcome = await service.refresh(repoRoot: repo.root.path)
    let goodSnapshot = try #require(goodOutcome.snapshot)
    try repo.remove()

    let missingOutcome = await service.refresh(repoRoot: repo.root.path)

    let model = try #require(await store.model(for: repo.root.path))
    #expect(missingOutcome.error?.code == .pathMissing)
    #expect(
      model.currentSnapshot.availability
        == GitRepositoryAvailability(state: .unavailable, reason: .pathMissing))
    #expect(model.lastKnownGoodSnapshot == goodSnapshot)
    #expect(model.currentSnapshot != goodSnapshot)
    #expect(model.lastError == missingOutcome.error)
  }

  @Test
  func refreshAfterGitDirectoryIsRemovedMarksCurrentSnapshotUnavailableAndPreservesLastKnownGood()
    async throws
  {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)
    let goodOutcome = await service.refresh(repoRoot: repo.root.path)
    let goodSnapshot = try #require(goodOutcome.snapshot)
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent(".git"))

    let nonRepoOutcome = await service.refresh(repoRoot: repo.root.path)

    let model = try #require(await store.model(for: repo.root.path))
    #expect(nonRepoOutcome.error?.code == .notARepository)
    #expect(
      model.currentSnapshot.availability
        == GitRepositoryAvailability(state: .unavailable, reason: .notARepository))
    #expect(model.lastKnownGoodSnapshot == goodSnapshot)
    #expect(model.currentSnapshot != goodSnapshot)
    #expect(model.lastError == nonRepoOutcome.error)
  }

  @Test
  func failingRefreshCommandRecordsGitExternalOperationTrace() async throws {
    let sink = RefreshTraceLineSink()
    let repoRoot = "/Users/example/projects/private-token/repo"
    let commandSummary =
      "git -C \(repoRoot) status -- Authorization: Bearer command-secret api_token=command-token"
    let runner = FixedGitCommandRunner(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data("fatal: token=stderr-token \(String(repeating: "x", count: 900))".utf8),
        exitCode: 128,
        commandSummary: commandSummary,
        stderrPreview: "fatal: token=stderr-token \(String(repeating: "x", count: 900))"
      )
    )
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: runner,
      diagnostics: GitDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    )

    _ = await service.refresh(repoRoot: repoRoot, slices: [.workingTree])

    let attributes = try Self.attributes(from: sink)
    let message = try #require(attributes["failure.message"] as? String)
    let summary = try #require(attributes["git.command_summary"] as? String)
    #expect(attributes["operation.category"] as? String == "git")
    #expect(attributes["operation.scope_id"] as? String == "repo")
    #expect(attributes["git.operation_family"] as? String == "status")
    #expect(message.count <= GitContractError.maxMessageLength)
    #expect(summary.count <= GitCommandResult.maxPreviewLength)
    #expect(summary == "git status repo=repo")
    #expect(summary.contains(repoRoot) == false)
    #expect(message.contains("stderr-token") == false)
    #expect(summary.contains("command-secret") == false)
    #expect(summary.contains("command-token") == false)
  }

  @Test
  func refreshFailureCompletesStoreWithStructuredGitError() async throws {
    let directory = try RefreshTemporaryDirectory()
    defer { try? directory.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)

    let outcome = await service.refresh(repoRoot: directory.url.path)

    let model = try #require(await store.model(for: directory.url.path))
    #expect(outcome.snapshot?.repositoryID.root == directory.canonicalPath)
    #expect(outcome.error?.code == .notARepository)
    #expect(outcome.error?.repoRoot == directory.canonicalPath)
    #expect(outcome.error?.operationFamily == .status)
    #expect(!outcome.successfulSlices.contains(.workingTree))
    #expect(
      outcome.error?.redactedCommandSummary == "git status repo=\(directory.url.lastPathComponent)")
    #expect(
      model.currentSnapshot.availability
        == GitRepositoryAvailability(state: .unavailable, reason: .notARepository))
    #expect(model.lastKnownGoodSnapshot == nil)
    #expect(model.lastError == outcome.error)
    #expect(model.pendingRefreshes.isEmpty)
  }

  @Test
  func genericRefreshStatusFailureMapsToFocusedRefreshFailedInRefreshContext() async throws {
    let directory = try RefreshTemporaryDirectory()
    defer { try? directory.remove() }
    let repoRoot = directory.url.path
    let runner = FixedGitCommandRunner(
      result: GitCommandResult(
        stdout: Data(),
        stderr: Data("fatal: transient read failure".utf8),
        exitCode: 1,
        commandSummary: "git -C \(repoRoot) status",
        stderrPreview: "fatal: transient read failure"
      )
    )
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)

    let outcome = await service.refresh(repoRoot: repoRoot)
    let error = try #require(outcome.error)

    #expect(error.code == .repoUnavailable)
    #expect(error.operationFamily == .status)
    #expect(error.focusedRepoUnavailableReason == .repoUnavailable)
    #expect(error.focusedRepoUnavailableReasonForRefreshContext == .refreshFailed)
  }

  private static func attributes(from sink: RefreshTraceLineSink) throws -> [String: Any] {
    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    return try #require(object["attributes"] as? [String: Any])
  }
}

private struct RefreshTemporaryDirectory {
  let url: URL
  let canonicalPath: String

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-refresh-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    canonicalPath = url.resolvingSymlinksInPath().standardizedFileURL.path
  }

  func remove() throws {
    try FileManager.default.removeItem(at: url)
  }
}

struct RefreshTemporaryGitRepository {
  let root: URL
  let canonicalRoot: String

  init(commitInitial: Bool = true) throws {
    let directory = try RefreshTemporaryDirectory()
    root = directory.url
    canonicalRoot = directory.canonicalPath
    do {
      try git(["init"])
      try git(["checkout", "-b", "main"])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.com"])
      if commitInitial {
        try write("tracked.txt", "initial\n")
        try git(["add", "tracked.txt"])
        try git(["commit", "-m", "Initial commit"])
      }
    } catch {
      try? remove()
      throw error
    }
  }

  func write(_ path: String, _ body: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(body.utf8).write(to: url)
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
      let message =
        String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
      throw RefreshGitTestFailure(description: message)
    }
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private struct RefreshGitTestFailure: Error, CustomStringConvertible {
  let description: String
}

private actor FixedGitCommandRunner: GitCommandRunning {
  private let result: GitCommandResult

  init(result: GitCommandResult) {
    self.result = result
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    result
  }
}

private actor RecordingGitCommandRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return await SynchronousGitCommandRunner().run(request)
  }
}

private actor CountingGitCommandRunner: GitCommandRunning {
  private(set) var count = 0

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    count += 1
    return .succeeded(stdout: Data(), stderr: Data())
  }
}

private actor SelectiveFailureGitCommandRunner: GitCommandRunning {
  let failingCommand: String

  init(failingCommand: String) {
    self.failingCommand = failingCommand
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    guard request.arguments.first == failingCommand else {
      return await SynchronousGitCommandRunner().run(request)
    }
    return GitCommandResult(
      stdout: Data(),
      stderr: Data("forced failure".utf8),
      exitCode: 1,
      commandSummary: "git \(failingCommand)",
      stderrPreview: "forced failure"
    )
  }
}

private actor MalformedStatusGitCommandRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    guard request.arguments.first == "status" else {
      return await SynchronousGitCommandRunner().run(request)
    }
    return .succeeded(stdout: Data("malformed".utf8), stderr: Data())
  }
}

actor ControlledRefreshRunner: GitCommandRunning {
  private var continuations: [CheckedContinuation<GitCommandResult, Never>?] = []

  func run(_: GitCommandRequest) async -> GitCommandResult {
    await withCheckedContinuation { continuation in
      continuations.append(continuation)
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while continuations.count < count { await Task.yield() }
  }

  func complete(at index: Int) {
    complete(at: index, stdout: Data())
  }

  func complete(at index: Int, stdout: Data) {
    continuations[index]?.resume(
      returning: .succeeded(stdout: stdout, stderr: Data()))
    continuations[index] = nil
  }

  func fail(at index: Int) {
    continuations[index]?.resume(
      returning: .failed(exitCode: 1, stdout: Data(), stderr: Data("failed".utf8)))
    continuations[index] = nil
  }
}

private actor RefreshCompletionProbe {
  private(set) var firstCompleted = false

  func recordFirst() {
    firstCompleted = true
  }
}

private actor RefreshAcceptanceGate {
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

struct SynchronousGitCommandRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", request.repoRoot] + request.arguments
    process.environment = Self.environment(overrides: request.environmentOverrides)
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr

    do {
      try process.run()
    } catch {
      return GitCommandResult(
        stdout: Data(),
        stderr: Data("git process failed to start".utf8),
        exitCode: 127,
        commandSummary: Self.commandSummary(for: request),
        stderrPreview: "git process failed to start"
      )
    }

    process.waitUntilExit()
    let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
    let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
    let boundedStdout = Self.bound(stdoutData, limit: request.stdoutLimit)
    let boundedStderr = Self.bound(stderrData, limit: request.stderrLimit)

    return GitCommandResult(
      stdout: boundedStdout.data,
      stderr: boundedStderr.data,
      exitCode: process.terminationStatus,
      commandSummary: Self.commandSummary(for: request),
      stdoutTruncated: boundedStdout.truncated,
      stderrTruncated: boundedStderr.truncated,
      stdoutPreview: Self.preview(boundedStdout.data),
      stderrPreview: Self.preview(boundedStderr.data)
    )
  }

  private static func environment(overrides: [String: String]) -> [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment.merge(overrides) { _, override in override }
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_PAGER"] = "cat"
    environment["PAGER"] = "cat"
    environment["NO_COLOR"] = "1"
    environment.removeValue(forKey: "GIT_EXTERNAL_DIFF")
    return environment
  }

  private static func commandSummary(for request: GitCommandRequest) -> String {
    GitDiagnosticText.commandSummary(
      repoRoot: request.repoRoot,
      arguments: request.arguments,
      secrets: Array(request.environmentOverrides.values)
    )
  }

  private static func preview(_ data: Data) -> String {
    GitDiagnosticText.commandPreview(String(data: data, encoding: .utf8) ?? "")
  }

  private static func bound(_ data: Data, limit: Int) -> (data: Data, truncated: Bool) {
    guard data.count > limit else {
      return (data, false)
    }
    return (Data(data.prefix(limit)), true)
  }
}

private final class RefreshTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
