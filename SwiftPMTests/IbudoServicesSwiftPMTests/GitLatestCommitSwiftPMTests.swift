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

}
