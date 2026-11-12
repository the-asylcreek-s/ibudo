import Foundation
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

    await runner.fail(at: 0)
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

  @Test
  func branchRefreshReadsAgainWhenACheckoutMovesHeadMidRead() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = CheckoutDuringBranchReadRunner(repo: repo)
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.branch])

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.branch.currentName == "other")
    #expect(await runner.branchReads == 2)
  }
}

/// Switches branches the first time the refs are listed, as a checkout racing the read would.
private actor CheckoutDuringBranchReadRunner: GitCommandRunning {
  let repo: RefreshTemporaryGitRepository
  private(set) var branchReads = 0

  init(repo: RefreshTemporaryGitRepository) { self.repo = repo }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.first == "for-each-ref", request.arguments.last == "refs/remotes" {
      branchReads += 1
      if branchReads == 1 { try? repo.git(["checkout", "-b", "other"]) }
    }
    return await SynchronousGitCommandRunner().run(request)
  }
}
