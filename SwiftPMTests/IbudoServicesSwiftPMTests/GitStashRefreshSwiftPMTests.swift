import IbudoCore
import IbudoServices
import Testing

struct GitStashRefreshSwiftPMTests {
  @Test func defaultRefreshIncludesStashesBeyondTwenty() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    for index in 0..<21 {
      try repo.write("tracked.txt", "stash \(index)\n")
      try repo.git(["stash", "push", "-m", "stash \(index)"])
    }
    let service = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())

    let outcome = await service.refresh(repoRoot: repo.root.path, slices: [.stash])
    let stashes = try #require(outcome.snapshot?.stashes)

    #expect(outcome.error == nil)
    #expect(stashes.map(\.ref) == (0..<21).map { "stash@{\($0)}" })
    #expect(stashes.first?.subject.contains("stash 20") == true)
    #expect(stashes.last?.subject.contains("stash 0") == true)
    #expect(stashes.map(\.index) == Array(0..<21))
    #expect(stashes.allSatisfy { $0.branchName == "main" })
    #expect(stashes.allSatisfy { $0.createdAt != nil })
    let oldest = try #require(stashes.last)
    let capturedEntry = try await GitCapturedDiffService().currentStashEntry(
      repoRoot: repo.root.path, objectID: oldest.objectID, requestID: GitRequestID("oldest-stash")
    )
    #expect(capturedEntry == oldest)
  }
}
