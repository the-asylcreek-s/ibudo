import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testBranchAvailabilityUsesStatusWhenRetainedBranchCurrentFlagsAreStale() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let topicObjectID = try GitObjectID(String(repeating: "2", count: 40))
    let remoteRef = "refs/remotes/origin/topic"
    let branches = [
      GitBranchEntry(
        fullRefName: "refs/heads/main",
        displayName: "main",
        kind: .local,
        objectID: try GitObjectID(String(repeating: "1", count: 40))
      ),
      GitBranchEntry(
        fullRefName: "refs/heads/topic",
        displayName: "topic",
        kind: .local,
        objectID: topicObjectID,
        upstreamFullRefName: remoteRef,
        isCurrent: true
      ),
      GitBranchEntry(
        fullRefName: remoteRef,
        displayName: "origin/topic",
        kind: .remoteTracking,
        objectID: topicObjectID,
        remoteName: "origin"
      ),
    ]
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: repo.lastPathComponent,
      branch: GitBranchSnapshot(currentName: "main"),
      branches: branches,
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [], changedFiles: []),
      availability: GitRepositoryAvailability(state: .available)
    )
    let refresher = RecordingGitRefreshService(snapshots: [snapshot])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        switchBranchRequest(repoRoot: repoRoot, ref: "refs/heads/topic"),
        context: context
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "git.delete_branch",
          payload: [
            "repository_id": .string(repoRoot),
            "full_ref_name": .string("refs/heads/topic"),
            "object_id": .string(topicObjectID.rawValue),
          ]
        ),
        context: context
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "git.checkout_remote_branch",
          payload: [
            "repository_id": .string(repoRoot),
            "remote_full_ref_name": .string(remoteRef),
            "local_name": .string("topic"),
          ]
        ),
        context: context
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        switchBranchRequest(repoRoot: repoRoot, ref: "refs/heads/main"),
        context: context
      ),
      .unavailable(GitBranchActionHandlers.currentBranch())
    )
  }
}

private func switchBranchRequest(repoRoot: String, ref: String) -> ActionRequest {
  ActionRequest(
    id: "git.switch_branch",
    payload: [
      "repository_id": .string(repoRoot),
      "full_ref_name": .string(ref),
    ]
  )
}
