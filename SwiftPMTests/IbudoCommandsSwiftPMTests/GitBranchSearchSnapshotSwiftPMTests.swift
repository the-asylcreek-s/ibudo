import Foundation
import IbudoCommands
@testable import IbudoCore
import Testing

struct GitBranchSearchSnapshotSwiftPMTests {
  private let repositoryID = GitRepositoryID(root: "/repo")

  @Test
  func indexedDerivedStateMatchesLegacyIncludingHierarchyOrderAndWorktrees() throws {
    let branches = try [
      branch("foo/bar"), branch("foo"), branch("foo/bar/baz"),
      branch("main", upstream: "refs/remotes/origin/main"),
      branch("occupied", upstream: "refs/remotes/origin/occupied", worktree: "/worktree"),
      branch("linked", upstream: "refs/remotes/origin/linked"),
      branch("conflict"), branch("foo", remote: true), branch("foo/bar", remote: true),
      branch("foo/bar/baz/more", remote: true), branch("main", remote: true),
      branch("occupied", remote: true), branch("linked", remote: true),
      branch("conflict", remote: true), branch("free", remote: true),
    ]
    for ordered in [branches, Array(branches.reversed())] {
      let index = try GitBranchPolicyIndex(branches: ordered)
      for entry in ordered where entry.kind == .remoteTracking {
        #expect(index.derivedLocalState(for: entry)
          == GitBranchPolicy.derivedLocalState(for: entry, among: ordered))
      }
    }
  }

  @Test
  func candidatesPreserveSearchResultsAndOnlySelectedRowsCheckAvailability() throws {
    let branches = try [branch("main"), branch("topic"), branch("topic", remote: true)]
    let status = GitBranchSnapshot(currentName: "main")
    let snapshot = try GitBranchSearchSnapshot(
      repositoryID: repositoryID, branches: branches, status: status)
    let context = context()
    let legacy = GitBranchRootSearchSource(
      repositoryID: repositoryID, branches: branches, status: status).rows(context: context)
    #expect(snapshot.candidates.map(\.id) == legacy.map(\.id))
    #expect(snapshot.candidates.allSatisfy {
      !$0.primaryAction.enabled && $0.primaryAction.payload == nil && $0.secondaryActions.isEmpty
    })
    for query in ["", "topic", "origin/topic", "main"] {
      let engine = RootSearchEngine()
      let candidateResults = engine.search(
        RootSearchQuery(query), rows: snapshot.candidates, usage: [:], context: context, limit: 2)
      let legacyResults = engine.search(
        RootSearchQuery(query), rows: legacy, usage: [:], context: context, limit: 2)
      let materialized = candidateResults.sections.flatMap(\.rows).compactMap {
        snapshot.materialize($0, context: context.capturedActionContext) { _, _ in .available }
      }
      #expect(materialized == legacyResults.sections.flatMap(\.rows))
    }
    let calls = AvailabilityCalls()
    let selected = try #require(snapshot.candidates.first { $0.title == "topic" })
    let materialized = snapshot.materialize(selected, context: context.capturedActionContext) {
      request, _ in
      calls.append(request.id)
      return .unavailable(GitBranchActionHandlers.mutationPending())
    }
    // Only the selected row is checked: switch and delete, then its upstream option (topic has a same-named remote).
    #expect(calls.values == ["git.switch_branch", "git.delete_branch", "git.set_upstream"])
    #expect(materialized?.primaryAction.enabled == false)
    #expect(materialized?.secondaryActions.first?.enabled == false)
    #expect(snapshot.materialize(selected, context: ActionContextSnapshot()) { _, _ in
      Issue.record("Missing repository must not validate actions")
      return .available
    } == nil)
    #expect(snapshot.materialize(selected, context: contextForOtherRepository()) { _, _ in
      Issue.record("Wrong repository must not validate actions")
      return .available
    } == nil)
  }

  @Test
  func materializedRowKeepsTheCandidatesScopedUsageID() throws {
    let snapshot = try GitBranchSearchSnapshot(
      repositoryID: repositoryID, branches: [branch("main"), branch("topic")],
      status: GitBranchSnapshot(currentName: "main"))
    let candidate = try #require(snapshot.candidates.first { $0.title == "topic" })
      .scopingUsage(toOwner: "server-a")
    #expect(RootSearchRow.isOwnerScopedUsageID(candidate.usageID))
    let materialized = snapshot.materialize(candidate, context: context().capturedActionContext) {
      _, _ in .available
    }
    #expect(materialized?.usageID == candidate.usageID)
  }

  @Test
  func currentBranchLeadsCandidatesAndOthersKeepTheirOrder() throws {
    let branches = try [
      branch("a"), branch("main", remote: true), branch("b"), branch("main"), branch("c"),
    ]
    let snapshot = try GitBranchSearchSnapshot(
      repositoryID: repositoryID, branches: branches, status: GitBranchSnapshot(currentName: "main"))
    #expect(
      snapshot.candidates.map(\.id) == [
        "git-branch:refs/heads/main", "git-branch:refs/heads/a",
        "git-branch:refs/remotes/origin/main", "git-branch:refs/heads/b",
        "git-branch:refs/heads/c",
      ])
    let detached = try GitBranchSearchSnapshot(
      repositoryID: repositoryID, branches: branches,
      status: GitBranchSnapshot(currentName: "main", isDetached: true))
    #expect(detached.candidates.map(\.id) == branches.map { "git-branch:\($0.fullRefName)" })
  }

  @Test
  func largeInputPreparationAndCancellation() async throws {
    let branches = try (0..<10_000).map { try branch("topic/\($0)", remote: $0.isMultiple(of: 2)) }
    let snapshot = try await GitBranchSearchSnapshot.prepare(
      repositoryID: repositoryID, branches: branches, status: GitBranchSnapshot())
    #expect(snapshot.candidates.count == branches.count)
    #expect(snapshot.candidates.map(\.id) == branches.map { "git-branch:\($0.fullRefName)" })
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await GitBranchSearchSnapshot.prepare(
        repositoryID: repositoryID, branches: branches, status: GitBranchSnapshot())
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let indexing = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try GitBranchPolicyIndex(branches: branches)
    }
    await #expect(throws: CancellationError.self) { try await indexing.value }
  }

  private func context() -> RootSearchContext {
    RootSearchContext(
      capturedActionContext: ActionContextSnapshot(
        repo: RepoActionContext(root: repositoryID.root, contextGeneration: 1)),
      activeContexts: [.gitPanel], paletteOpen: true)
  }

  private func contextForOtherRepository() -> ActionContextSnapshot {
    ActionContextSnapshot(repo: RepoActionContext(root: "/other", contextGeneration: 1))
  }

  private func branch(
    _ name: String, remote: Bool = false, upstream: String? = nil, worktree: String? = nil
  ) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: remote ? "refs/remotes/origin/\(name)" : "refs/heads/\(name)",
      displayName: name, kind: remote ? .remoteTracking : .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)),
      remoteName: remote ? "origin" : nil, upstreamFullRefName: upstream,
      checkedOutWorktreePath: worktree)
  }
}

private final class AvailabilityCalls: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [ActionID] = []

  var values: [ActionID] { lock.withLock { recorded } }

  func append(_ id: ActionID) {
    lock.withLock { recorded.append(id) }
  }
}
