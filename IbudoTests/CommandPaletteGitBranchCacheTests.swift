import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class CommandPaletteGitBranchCacheTests: XCTestCase {
  func testRepeatedQueriesReusePreparationAndMaterializeOnlyRankedRowsWithLiveAvailability() async throws {
    let cache = CommandPaletteGitBranchCache()
    let input = try input(count: 200)
    let prepared = try await cache.snapshot(for: input)
    let snapshot = try XCTUnwrap(prepared)
    let context = ActionContextSnapshot(repo: RepoActionContext(root: "/repo", contextGeneration: 1))
    let calls = BranchCacheAvailabilityCalls()
    for query in ["topic", "topic1", "topic"] {
      let cached = try await cache.snapshot(for: input)
      let reused = try XCTUnwrap(cached)
      let result = try await CommandPaletteRootSearchEvaluator().evaluate(
        CommandPaletteRootSearchSnapshot(
          query: RootSearchQuery(query),
          context: RootSearchContext(
            capturedActionContext: context, activeContexts: [.gitPanel], paletteOpen: true),
          nonFileRows: reused.candidates, usage: [:], fileRoot: nil, fileRecords: []))
      calls.reset()
      let rows = CommandPaletteGitBranchCache.materialize(
        result.sections, snapshot: snapshot, context: context,
        availability: { _, _ in calls.record(); return .available }).flatMap(\.rows)
      XCTAssertEqual(rows.count, 50)
      XCTAssertEqual(calls.count, 100)
      XCTAssertTrue(rows.allSatisfy { $0.primaryAction.enabled })
      let pending = CommandPaletteGitBranchCache.materialize(
        result.sections, snapshot: snapshot, context: context,
        availability: { _, _ in .unavailable(GitBranchActionHandlers.mutationPending()) })
      XCTAssertTrue(pending.flatMap(\.rows).allSatisfy { !$0.primaryAction.enabled })
    }
    XCTAssertEqual(cache.preparationCount, 1)
  }

  func testAcceptedBranchAndCurrentBranchChangesRebuildButIdenticalInputDoesNot() async throws {
    let cache = CommandPaletteGitBranchCache()
    let initial = try input()
    _ = try await cache.snapshot(for: initial)
    _ = try await cache.snapshot(for: initial)
    XCTAssertEqual(cache.preparationCount, 1)
    _ = try await cache.snapshot(for: CommandPaletteGitBranchInput(
      repositoryID: initial.repositoryID, branches: initial.branches,
      status: initial.status, acceptedAt: Date(timeIntervalSince1970: 2)))
    XCTAssertEqual(cache.preparationCount, 1)
    for changed in [
      CommandPaletteGitBranchInput(
        repositoryID: initial.repositoryID, branches: initial.branches,
        status: GitBranchSnapshot(currentName: "topic0"), acceptedAt: initial.acceptedAt),
      try input(count: 2),
      CommandPaletteGitBranchInput(
        repositoryID: GitRepositoryID(root: "/other"), branches: initial.branches,
        status: initial.status, acceptedAt: initial.acceptedAt),
    ] {
      _ = try await cache.snapshot(for: changed)
    }
    XCTAssertEqual(cache.preparationCount, 4)
    _ = try await cache.snapshot(for: nil)
    _ = try await cache.snapshot(for: initial)
    XCTAssertEqual(cache.preparationCount, 5)
  }

  /// A branch refresh landing mid-search that re-accepts the same branches must not stale the search.
  func testSearchStaysCurrentWhenOnlyTheAcceptanceTimeMoves() throws {
    let searched = try input()
    let reaccepted = CommandPaletteGitBranchInput(
      repositoryID: searched.repositoryID, branches: searched.branches, status: searched.status,
      acceptedAt: Date(timeIntervalSince1970: 2))
    XCTAssertNotEqual(searched, reaccepted)
    XCTAssertTrue(CommandPaletteGitBranchInput.searchIsCurrent(searched, reaccepted))
    XCTAssertTrue(CommandPaletteGitBranchInput.searchIsCurrent(nil, nil))
    XCTAssertFalse(CommandPaletteGitBranchInput.searchIsCurrent(searched, nil))
    XCTAssertFalse(CommandPaletteGitBranchInput.searchIsCurrent(nil, searched))
    XCTAssertFalse(CommandPaletteGitBranchInput.searchIsCurrent(searched, try input(count: 2)))
    let switchedBranch = CommandPaletteGitBranchInput(
      repositoryID: searched.repositoryID, branches: searched.branches,
      status: GitBranchSnapshot(currentName: "topic0"), acceptedAt: searched.acceptedAt)
    XCTAssertFalse(CommandPaletteGitBranchInput.searchIsCurrent(searched, switchedBranch))
  }

  func testCancelledQueryDoesNotPoisonSharedPreparation() async throws {
    let cache = CommandPaletteGitBranchCache()
    let input = try input(count: 10_000)
    let cancelled = Task { try await cache.snapshot(for: input) }
    // Let the first caller create the shared worker before the replacement arrives.
    await Task.yield()
    cancelled.cancel()
    let replacement = try await cache.snapshot(for: input)
    XCTAssertEqual(replacement?.candidates.count, 10_000)
    XCTAssertEqual(cache.preparationCount, 1)
    do {
      _ = try await cancelled.value
      XCTFail("Cancelled query must not publish")
    } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
  }

  func testEndpointChangesInvalidateAndWrongEndpointCannotMaterialize() async throws {
    let cache = CommandPaletteGitBranchCache()
    let local = try input()
    _ = try await cache.snapshot(for: local)
    let profile = try SSHProfile(
      id: UUID(), profileRevision: 1, displayName: "Test", address: "example.com",
      username: "test", createdAt: Date(), updatedAt: Date())
    let remote = CommandPaletteGitBranchInput(
      repositoryID: GitRepositoryID(
        root: local.repositoryID.root, endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile))),
      branches: local.branches, status: local.status, acceptedAt: local.acceptedAt)
    let prepared = try await cache.snapshot(for: remote)
    let snapshot = try XCTUnwrap(prepared)
    XCTAssertEqual(cache.preparationCount, 2)
    let sections = CommandPaletteGitBranchCache.materialize(
      [RootSearchSection(title: "Results", rows: snapshot.candidates)], snapshot: snapshot,
      context: ActionContextSnapshot(repo: RepoActionContext(root: "/repo", contextGeneration: 1)),
      availability: { _, _ in
        XCTFail("Wrong endpoint must be rejected before checking availability")
        return .available
      })
    XCTAssertTrue(sections.isEmpty)
  }

  private func input(count: Int = 1) throws -> CommandPaletteGitBranchInput {
    CommandPaletteGitBranchInput(
      repositoryID: GitRepositoryID(root: "/repo"),
      branches: try (0..<count).map {
        GitBranchEntry(
          fullRefName: "refs/heads/topic\($0)", displayName: "topic\($0)", kind: .local,
          objectID: try GitObjectID(String(repeating: "a", count: 40)))
      }, status: GitBranchSnapshot(currentName: "main"),
      acceptedAt: Date(timeIntervalSince1970: 1))
  }
}

private final class BranchCacheAvailabilityCalls: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func record() { lock.withLock { value += 1 } }
  func reset() { lock.withLock { value = 0 } }
}
