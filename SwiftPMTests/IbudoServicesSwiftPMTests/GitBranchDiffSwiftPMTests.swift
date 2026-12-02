import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitBranchDiffSwiftPMTests", .serialized)
struct GitBranchDiffSwiftPMTests {
  private let service = GitCapturedDiffService()

  /// main: initial → main.txt. feature (checked out): initial → feature.txt, plus an unstaged edit
  /// and an untracked file.
  private func featureRepository() throws -> RefreshTemporaryGitRepository {
    let repo = try RefreshTemporaryGitRepository()
    try repo.git(["checkout", "-b", "feature"])
    try repo.write("feature.txt", "feature\n")
    try repo.git(["add", "feature.txt"])
    try repo.git(["commit", "-m", "feature"])
    try repo.git(["checkout", "main"])
    try repo.write("main.txt", "main\n")
    try repo.git(["add", "main.txt"])
    try repo.git(["commit", "-m", "main"])
    try repo.git(["checkout", "feature"])
    try repo.write("tracked.txt", "edited\n")
    try repo.write("untracked.txt", "new\n")
    return repo
  }

  @Test
  func checkoutBaseDiffsFromTheMergeBaseIncludingUncommittedWork() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }

    for refs in [GitBranchScopeRefs(), GitBranchScopeRefs(base: "refs/heads/feature")] {
      let snapshot = try await service.acquire(request(repo, .branch(refs, direct: false)))
      #expect(paths(snapshot) == ["feature.txt", "tracked.txt", "untracked.txt"])
      #expect(snapshot.branch == GitBranchDiffResolution(
        against: "main", outcome: .compared, includesWorkingTree: true, currentBranch: "refs/heads/feature"))
    }
  }

  @Test
  func otherBaseDiffsCommitsOnly() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "-b", "other"])

    let snapshot = try await service.acquire(
      request(repo, .branch(GitBranchScopeRefs(base: "refs/heads/feature", against: "refs/heads/main"), direct: false)))
    #expect(paths(snapshot) == ["feature.txt"])
    #expect(snapshot.branch?.includesWorkingTree == false)
  }

  @Test
  func unrelatedHistoryReportsNoMergeBaseAndDirectComparesSnapshots() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "--orphan", "unrelated"])
    try repo.git(["rm", "-rf", "--cached", "."])
    try repo.write("orphan.txt", "orphan\n")
    try repo.git(["add", "orphan.txt"])
    try repo.git(["commit", "-m", "orphan"])
    try repo.git(["checkout", "-f", "feature"])
    let refs = GitBranchScopeRefs(against: "refs/heads/unrelated")

    let merged = try await service.acquire(request(repo, .branch(refs, direct: false)))
    #expect(merged.branch?.outcome == .noCommonHistory)
    #expect(merged.document.files.isEmpty)

    let direct = try await service.acquire(request(repo, .branch(refs, direct: true)))
    #expect(direct.branch?.outcome == .compared)
    #expect(direct.branch?.includesWorkingTree == false)
    #expect(paths(direct).contains("feature.txt"))
    #expect(paths(direct).contains("orphan.txt"))
    #expect(!paths(direct).contains("untracked.txt"))
  }

  @Test
  func automaticWithoutADefaultBranchHasNothingToCompare() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "-m", "main", "feature"])

    let snapshot = try await service.acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false)))
    #expect(snapshot.branch?.outcome == .noAgainstRef)
    #expect(snapshot.document.files.isEmpty)
  }

  @Test
  func refsMustBeFullRefNames() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    for against in ["main", "--output=/tmp/x", "refs/heads/a..b"] {
      await #expect(throws: GitCapturedDiffError.objectUnavailable) {
        try await service.acquire(request(repo, .branch(GitBranchScopeRefs(against: against), direct: false)))
      }
    }
  }

  private func request(
    _ repo: RefreshTemporaryGitRepository, _ source: GitCapturedDiffSource
  ) -> GitCapturedDiffRequest {
    GitCapturedDiffRequest(
      repoRoot: repo.canonicalRoot, requestID: GitRequestID(UUID().uuidString),
      documentID: "branch", generation: 1, source: source)
  }

  private func paths(_ snapshot: GitCapturedDiffSnapshot) -> [String] {
    snapshot.document.files.map(\.displayPath).sorted()
  }
}
