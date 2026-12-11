import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitBranchUpstreamAvailabilityTests: XCTestCase {
  func testFastForwardNeedsABehindBranchThatIsFreeToMove() throws {
    let snapshot = try snapshot([
      local("behind", .behind(2)),
      local("linked", .behind(1), worktree: "/elsewhere"),
      local("ahead", .ahead(1)),
      local("uptodate", .upToDate),
      local("diverged", .diverged(ahead: 1, behind: 1)),
      local("gone", .gone),
      local("none", nil),
    ])

    func unavailable(_ name: String, current: String? = "refs/heads/main") -> String? {
      GitFocusedRepoRuntimeStore.upstreamActionUnavailability(
        request("git.fast_forward_branch", ["full_ref_name": "refs/heads/\(name)"]),
        snapshot: snapshot, currentFullRef: current
      )?.diagnosticCode
    }

    XCTAssertNil(unavailable("behind"))
    XCTAssertEqual(unavailable("linked"), "git_branch_other_worktree")
    XCTAssertNil(unavailable("linked", current: "refs/heads/linked"))
    XCTAssertEqual(unavailable("ahead"), "git_branch_fast_forward_not_needed")
    XCTAssertEqual(unavailable("uptodate"), "git_branch_fast_forward_not_needed")
    XCTAssertEqual(unavailable("diverged"), "git_branch_fast_forward_diverged")
    XCTAssertEqual(unavailable("gone"), "git_branch_upstream_gone")
    XCTAssertEqual(unavailable("none"), "git_branch_upstream_missing")
    XCTAssertEqual(unavailable("missing"), "missing_git_branch_target")
  }

  func testUnsetIsOfferedForAGoneUpstreamButNotWithoutOne() throws {
    let snapshot = try snapshot([local("gone", .gone), local("none", nil)])

    func unavailable(_ name: String) -> String? {
      GitFocusedRepoRuntimeStore.upstreamActionUnavailability(
        request("git.unset_upstream", ["full_ref_name": "refs/heads/\(name)"]),
        snapshot: snapshot, currentFullRef: nil
      )?.diagnosticCode
    }

    XCTAssertNil(unavailable("gone"))
    XCTAssertEqual(unavailable("none"), "git_branch_upstream_missing")
  }

  func testSetUpstreamNeedsAnExistingRemoteTrackingRef() throws {
    let snapshot = try snapshot([local("topic", nil), remote("origin", "topic")])

    func unavailable(_ upstream: String) -> String? {
      GitFocusedRepoRuntimeStore.upstreamActionUnavailability(
        request(
          "git.set_upstream",
          ["full_ref_name": "refs/heads/topic", "upstream_full_ref_name": upstream]),
        snapshot: snapshot, currentFullRef: nil
      )?.diagnosticCode
    }

    XCTAssertNil(unavailable("refs/remotes/origin/topic"))
    XCTAssertEqual(unavailable("refs/remotes/origin/nope"), "missing_git_branch_target")
  }

  private func request(_ id: String, _ payload: [String: String]) -> ActionRequest {
    ActionRequest(id: ActionID(id), payload: payload.mapValues { .string($0) })
  }

  private func snapshot(_ branches: [GitBranchEntry]) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repo"),
      displayName: "repo",
      branch: GitBranchSnapshot(currentName: "main"),
      branches: branches,
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [], changedFiles: []),
      availability: GitRepositoryAvailability(state: .available)
    )
  }

  private func local(
    _ name: String, _ track: GitBranchUpstreamTrack?, worktree: String? = nil
  ) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/heads/\(name)", displayName: name, kind: .local,
      objectID: try GitObjectID(String(repeating: "1", count: 40)),
      upstreamFullRefName: track == nil ? nil : "refs/remotes/origin/\(name)",
      upstreamTrack: track, checkedOutWorktreePath: worktree)
  }

  private func remote(_ remote: String, _ name: String) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/remotes/\(remote)/\(name)", displayName: "\(remote)/\(name)",
      kind: .remoteTracking, objectID: try GitObjectID(String(repeating: "1", count: 40)),
      remoteName: remote)
  }
}
