import Foundation
import IbudoCore
import IbudoServices
import Testing

/// The notice reads what a real refresh reports, not hand-built snapshots.
@Suite("GitRemoteSyncNoticeRepositorySwiftPMTests")
struct GitRemoteSyncNoticeRepositorySwiftPMTests {
  private func body(
    _ repository: DisposableRemoteSyncRepository, action: GitRemoteSyncAction = .push
  ) async throws -> String? {
    let outcome = await GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())
      .refresh(repoRoot: repository.local)
    let snapshot = try #require(outcome.snapshot)
    return GitRemoteSyncNotice.make(
      action: action, outcome: .succeeded, diagnosticCode: nil, snapshot: snapshot)?.body
  }

  @Test
  func trackedBranchReportsItsRelationAfterLocalAndRemoteChanges() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    #expect(try await body(repository) == "topic is up to date with upstream/review")

    try repository.git(["commit", "--allow-empty", "-m", "ahead"])
    #expect(try await body(repository) == "topic is 1 ahead of upstream/review")

    _ = try repository.makeExternalCommit(contents: "remote\n")
    try repository.git(["fetch", "upstream"])
    #expect(try await body(repository) == "topic is 1 ahead, 1 behind upstream/review")
  }

  @Test
  func deletedTrackingRefKeepsTheUpstreamNameAndReportsItGone() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["update-ref", "-d", "refs/remotes/upstream/review"])

    #expect(try await body(repository) == "topic's upstream upstream/review no longer exists")
  }

  @Test
  func branchWithoutUpstreamReportsNone() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["branch", "--unset-upstream"])

    #expect(try await body(repository) == "topic has no upstream")
  }
}
