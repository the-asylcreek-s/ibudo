import Foundation
import IbudoCore
import IbudoServices
import Testing

struct GitBranchComparisonServiceSwiftPMTests {
  private let service = GitBranchComparisonService()

  @Test
  func clonedRepositoryUsesOriginHead() async throws {
    let upstream = try RefreshTemporaryGitRepository()
    defer { try? upstream.remove() }
    try upstream.git(["checkout", "-b", "trunk"])
    let clone = try RefreshTemporaryGitRepository(commitInitial: false)
    defer { try? clone.remove() }
    try clone.git(["remote", "add", "origin", upstream.root.path])
    try clone.git(["fetch", "origin"])
    try clone.git(["remote", "set-head", "origin", "trunk"])

    let ref = try await service.automaticAgainstRef(repositoryID: id(clone))
    #expect(
      ref == GitComparisonRef(displayName: "origin/trunk", fullRefName: "refs/remotes/origin/trunk")
    )
  }

  @Test
  func remoteWithoutHeadFallsBackToRemoteMain() async throws {
    let upstream = try RefreshTemporaryGitRepository()
    defer { try? upstream.remove() }
    let repo = try RefreshTemporaryGitRepository(commitInitial: false)
    defer { try? repo.remove() }
    try repo.git(["remote", "add", "upstream", upstream.root.path])
    try repo.git(["fetch", "upstream"])
    // Recent git records the remote HEAD on fetch; remove it to model a remote added later.
    try repo.git(["remote", "set-head", "upstream", "--delete"])

    let ref = try await service.automaticAgainstRef(repositoryID: id(repo))
    #expect(ref?.displayName == "upstream/main")
  }

  @Test
  func knownDefaultBranchPrefersRemoteThenLocal() async throws {
    let upstream = try RefreshTemporaryGitRepository()
    defer { try? upstream.remove() }
    try upstream.git(["branch", "develop"])
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "release"])
    try repo.git(["remote", "add", "origin", upstream.root.path])
    try repo.git(["fetch", "origin"])
    try repo.git(["remote", "set-head", "origin", "--delete"])

    let remote = try await service.automaticAgainstRef(
      repositoryID: id(repo), knownDefaultBranch: "develop")
    #expect(remote?.fullRefName == "refs/remotes/origin/develop")
    let local = try await service.automaticAgainstRef(
      repositoryID: id(repo), knownDefaultBranch: "release")
    #expect(local == GitComparisonRef(displayName: "release", fullRefName: "refs/heads/release"))
  }

  @Test
  func repositoryWithoutRemoteUsesLocalDefaultNames() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    #expect(
      try await service.automaticAgainstRef(repositoryID: id(repo))?.fullRefName
        == "refs/heads/main")
    try repo.git(["branch", "-m", "main", "master"])
    #expect(try await service.automaticAgainstRef(repositoryID: id(repo))?.displayName == "master")
  }

  @Test
  func nothingFoundReturnsNil() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "-m", "main", "feature"])
    #expect(try await service.automaticAgainstRef(repositoryID: id(repo)) == nil)
  }

  @Test
  func mergeBaseReturnsCommonCommit() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let base = try await headObjectID(repo)
    try repo.git(["checkout", "-b", "feature"])
    try repo.git(["commit", "--allow-empty", "-m", "feature"])
    try repo.git(["checkout", "main"])
    try repo.git(["commit", "--allow-empty", "-m", "main"])

    let result = try await service.mergeBase(repositoryID: id(repo), "main", "feature")
    #expect(result == .commit(base))
  }

  @Test
  func unrelatedHistoriesHaveNoCommonHistory() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "--orphan", "other"])
    try repo.git(["commit", "--allow-empty", "-m", "orphan"])

    let result = try await service.mergeBase(repositoryID: id(repo), "main", "other")
    #expect(result == .noCommonHistory)
  }

  @Test
  func unknownRefIsAnError() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    await #expect(throws: GitBranchComparisonError.self) {
      try await service.mergeBase(repositoryID: id(repo), "main", "missing")
    }
  }

  private func headObjectID(_ repo: RefreshTemporaryGitRepository) async throws -> GitObjectID {
    let result = await GitProcessCommandRunner().run(
      GitCommandRequest(
        repoRoot: repo.canonicalRoot, arguments: ["rev-parse", "HEAD"], timeout: 5,
        requestID: GitRequestID("test-head")))
    return try GitObjectID(
      (String(bytes: result.stdout, encoding: .utf8) ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
    )
  }

  private func id(_ repo: RefreshTemporaryGitRepository) -> GitRepositoryID {
    GitRepositoryID(root: repo.canonicalRoot)
  }
}
