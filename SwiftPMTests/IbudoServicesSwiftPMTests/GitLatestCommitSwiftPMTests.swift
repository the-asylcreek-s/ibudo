import Foundation
import IbudoCore
import IbudoServices
import Testing

struct GitLatestCommitSwiftPMTests {
  @Test
  func branchRefreshPublishesLatestCommitWithoutHistoryAndUpdatesAfterAmend() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)
    let initial = await service.refresh(repoRoot: repo.root.path, slices: [.branch])
    let head = try #require(initial.snapshot?.branch.latestCommit)
    #expect(head.subject == "Initial commit")
    #expect(head.body == nil)
    #expect(initial.snapshot?.recentHistory.isEmpty == true)
    try repo.git(["commit", "--amend", "-m", "Updated subject", "-m", "First paragraph.\n\nSecond paragraph."])
    let updated = await service.refresh(repoRoot: repo.root.path, slices: [.branch])
    #expect(updated.snapshot?.branch.latestCommit?.subject == "Updated subject")
    #expect(updated.snapshot?.branch.latestCommit?.body == "First paragraph.\n\nSecond paragraph.")
    #expect(updated.snapshot?.branch.latestCommit?.hash != head.hash)
    #expect(updated.snapshot?.recentHistory.isEmpty == true)
  }

  @Test
  func latestCommitFollowsTheListedBranchWhenHeadMovesBetweenReads() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "-b", "moved"])
    try repo.git(["commit", "--allow-empty", "-m", "Moved commit"])
    try repo.git(["checkout", "main"])
    let runner = MovedHeadRunner()
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(), commandRunner: runner)

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.branch])

    #expect(outcome.snapshot?.branch.currentName == "main")
    #expect(outcome.snapshot?.branch.latestCommit?.subject == "Initial commit")
    #expect(await runner.headReads == 1)
  }
}

/// Answers the latest commit read of HEAD as if HEAD were already on `moved`.
private actor MovedHeadRunner: GitCommandRunning {
  private(set) var headReads = 0

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    var arguments = request.arguments
    if arguments.first == "log", arguments.dropLast().last?.hasPrefix("--format=") == true {
      headReads += 1
      arguments.insert("moved", at: arguments.count - 1)
    }
    return await SynchronousGitCommandRunner().run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID, arguments: arguments,
        environmentOverrides: request.environmentOverrides, timeout: request.timeout,
        requestID: request.requestID))
  }
}
