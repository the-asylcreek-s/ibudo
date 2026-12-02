import IbudoCore
import Testing

@Suite("GitRemotePollHistoryPolicySwiftPMTests")
struct GitRemotePollHistoryPolicySwiftPMTests {
  private let presented: Set<GitRepositoryRefreshSlice> = [.branch, .workingTree, .history]

  @Test
  func pollReadsHistoryUntilItHasBeenRead() {
    var policy = GitRemotePollHistoryPolicy()
    #expect(policy.pollSlices(presented: presented) == presented)

    policy.record(successfulSlices: [.branch, .workingTree], snapshot: snapshot(head: "a"))
    #expect(policy.pollSlices(presented: presented) == presented)
  }

  @Test
  func pollSkipsHistoryWhileHeadIsUnchangedAndReadsItWhenHeadMoves() {
    var policy = GitRemotePollHistoryPolicy()
    policy.record(successfulSlices: presented, snapshot: snapshot(head: "a"))
    #expect(policy.pollSlices(presented: presented) == [.branch, .workingTree])

    policy.record(successfulSlices: [.branch, .workingTree], snapshot: snapshot(head: "b", history: "a"))
    #expect(policy.pollSlices(presented: presented) == presented)

    policy.record(successfulSlices: presented, snapshot: snapshot(head: "b"))
    #expect(policy.pollSlices(presented: presented) == [.branch, .workingTree])
  }

  @Test
  func pollWithoutBranchReadsHistoryOnce() {
    var policy = GitRemotePollHistoryPolicy()
    let paneOnly: Set<GitRepositoryRefreshSlice> = [.workingTree, .history]
    policy.record(successfulSlices: paneOnly, snapshot: snapshot(head: "a"))
    #expect(policy.pollSlices(presented: paneOnly) == [.workingTree])
  }

  @Test
  func pollWithoutPresentedHistoryIsUnchanged() {
    let policy = GitRemotePollHistoryPolicy()
    #expect(policy.pollSlices(presented: [.workingTree]) == [.workingTree])
  }

  private func snapshot(head: Character, history: Character? = nil) -> GitRepositorySnapshot {
    func entry(_ character: Character) -> GitHistoryEntry {
      GitHistoryEntry(objectID: try! GitObjectID(String(repeating: character, count: 40)), authorName: "A", subject: "S")
    }
    return GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repo"), displayName: "repo",
      branch: GitBranchSnapshot(latestCommit: entry(head)), recentHistory: [entry(history ?? head)])
  }
}
