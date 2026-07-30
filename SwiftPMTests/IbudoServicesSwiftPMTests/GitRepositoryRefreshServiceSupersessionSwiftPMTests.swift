import IbudoCore
import IbudoServices
import Testing

extension GitRepositoryRefreshServiceSwiftPMTests {
  @Test
  func branchSupersessionIgnoresUnrelatedWorkingTreeSuccess() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let seededBranch = GitBranchEntry(
      fullRefName: "refs/heads/main",
      displayName: "main",
      kind: .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)),
      isCurrent: true
    )
    let seed = await store.beginRefresh(repoRoot: repo.root.path, slices: [.branch])
    _ = await store.completeRefresh(
      request: seed,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: seed.repoRoot),
          displayName: "seed",
          branches: [seededBranch],
          availability: GitRepositoryAvailability(state: .available)
        )
      ),
      slices: [.branch]
    )
    let runner = ControlledRefreshRunner()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)

    let firstBranch = Task {
      await service.refresh(repoRoot: repo.root.path, slices: [.branch])
    }
    await runner.waitForRequestCount(1)
    let secondBranch = Task {
      await service.refresh(repoRoot: repo.root.path, slices: [.branch])
    }
    await runner.waitForRequestCount(2)
    let workingTree = Task {
      await service.refresh(repoRoot: repo.root.path, slices: [.workingTree])
    }
    await runner.waitForRequestCount(3)

    await runner.complete(at: 0)
    await runner.waitForRequestCount(4)
    await runner.complete(at: 3)
    await runner.complete(at: 2)
    let workingTreeOutcome = await workingTree.value
    await runner.fail(at: 1)
    let firstBranchOutcome = await firstBranch.value
    let secondBranchOutcome = await secondBranch.value
    let model = try #require(await store.model(for: repo.root.path))

    #expect(workingTreeOutcome.error == nil)
    #expect(firstBranchOutcome.error?.code == .staleResult)
    #expect(secondBranchOutcome.error != nil)
    #expect(model.currentSnapshot.branches == [seededBranch])
    #expect(model.lastKnownGoodSnapshot?.branches == [seededBranch])
  }
}
