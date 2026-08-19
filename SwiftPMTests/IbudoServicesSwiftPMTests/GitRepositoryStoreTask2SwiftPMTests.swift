import IbudoCore
import IbudoServices
import Testing

extension GitRepositoryStoreSwiftPMTests {
  @Test
  func combinedUnavailableRefreshPreservesAcceptedBranchTruth() async throws {
    let store = GitRepositoryStore()
    let remote = try GitRemoteName("team/origin")
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingRef = try GitFullRef("refs/cache/truth/release/custom")
    let branch = GitBranchSnapshot(
      currentName: "main", upstreamName: trackingRef.rawValue, upstreamRemoteName: remote,
      upstreamRemoteFullRef: try GitFullRef("refs/heads/release/custom"),
      upstreamTrackingFullRef: trackingRef, upstreamTrackingObjectID: objectID,
      aheadCount: 5, behindCount: 1)
    let entry = GitBranchEntry(
      fullRefName: "refs/heads/main",
      displayName: "main",
      kind: .local,
      objectID: objectID,
      upstreamFullRefName: trackingRef.rawValue,
      isCurrent: true)
    let accepted = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    _ = await store.completeRefresh(
      request: accepted,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: "/repo"),
          displayName: "repo",
          branch: branch,
          branches: [entry],
          configuredRemoteNames: [remote],
          availability: GitRepositoryAvailability(state: .available))),
      slices: [.branch])
    let combined = await store.beginRefresh(
      repoRoot: "/repo", slices: [.branch, .workingTree])

    let outcome = await store.completeRefresh(
      request: combined,
      result: .failure(
        GitContractError(
          code: .notARepository,
          repoRoot: "/repo",
          operationFamily: .status,
          diagnosticCode: "git_not_repository",
          retrySuitability: .retryable,
          message: "Unavailable.")),
      slices: [.branch, .workingTree])

    let snapshot = try #require(outcome.snapshot)
    #expect(snapshot.availability.state == .unavailable)
    #expect(snapshot.branch == branch)
    #expect(snapshot.branches == [entry])
    #expect(snapshot.configuredRemoteNames == [remote])
  }

  @Test
  func workingTreeUnavailablePreservesAcceptedBranchTruth() async throws {
    let store = GitRepositoryStore()
    let remote = try GitRemoteName("team/origin")
    let branchEntry = GitBranchEntry(
      fullRefName: "refs/heads/main",
      displayName: "main",
      kind: .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)),
      isCurrent: true)
    let branchRequest = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    _ = await store.completeRefresh(
      request: branchRequest,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: "/repo"),
          displayName: "repo",
          branch: GitBranchSnapshot(currentName: "main", aheadCount: 4, behindCount: 2),
          branches: [branchEntry],
          configuredRemoteNames: [remote],
          availability: GitRepositoryAvailability(state: .available))),
      slices: [.branch])
    let workingTreeRequest = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])

    let outcome = await store.completeRefresh(
      request: workingTreeRequest,
      result: .failure(
        GitContractError(
          code: .notARepository,
          repoRoot: "/repo",
          operationFamily: .status,
          diagnosticCode: "git_not_repository",
          retrySuitability: .retryable,
          message: "Unavailable.")),
      slices: [.workingTree])

    let snapshot = try #require(outcome.snapshot)
    #expect(snapshot.availability.state == .unavailable)
    #expect(snapshot.workingTree == GitWorkingTreeSnapshot())
    #expect(
      snapshot.branch == GitBranchSnapshot(currentName: "main", aheadCount: 4, behindCount: 2))
    #expect(snapshot.branches == [branchEntry])
    #expect(snapshot.configuredRemoteNames == [remote])
  }

  @Test
  func branchTruthSurvivesWorkingTreePartialMergeFailureAndStaleDiscard() async throws {
    let store = GitRepositoryStore()
    let branchRequest = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    let remotes = [try GitRemoteName("-evil"), try GitRemoteName("team/origin")]
    _ = await store.completeRefresh(
      request: branchRequest,
      result: .success(
        task2StoreSnapshot(branchName: "main", ahead: 2, behind: 3, remotes: remotes)),
      slices: [.branch])
    let workingTreeRequest = await store.beginRefresh(repoRoot: "/repo", slices: [.workingTree])
    _ = await store.completeRefresh(
      request: workingTreeRequest,
      result: .success(
        GitRepositorySnapshot(
          repositoryID: GitRepositoryID(root: "/repo"),
          displayName: "repo",
          branch: GitBranchSnapshot(currentName: "wrong"),
          configuredRemoteNames: [try GitRemoteName("wrong")],
          workingTree: GitWorkingTreeSnapshot(
            statusBuckets: [.unstaged], changedFiles: [GitChangedFile(path: "kept.txt")]))),
      slices: [.workingTree])
    let failed = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    _ = await store.completeRefresh(
      request: failed,
      result: .failure(
        GitErrorClassifier.commandFailed(
          repoRoot: "/repo", operationFamily: .branch, message: "failed")),
      slices: [.branch])
    let retained = try #require(await store.model(for: "/repo"))
    #expect(retained.currentSnapshot.branch.currentName == "main")
    #expect(retained.currentSnapshot.branch.aheadCount == 2)
    #expect(retained.currentSnapshot.branch.behindCount == 3)
    #expect(retained.currentSnapshot.configuredRemoteNames == remotes)
    #expect(retained.currentSnapshot.workingTree.changedFiles.map(\.path) == ["kept.txt"])
    let stale = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    let current = await store.beginRefresh(repoRoot: "/repo", slices: [.branch])
    _ = await store.completeRefresh(
      request: current,
      result: .success(
        task2StoreSnapshot(branchName: nil, detachedOID: String(repeating: "b", count: 40))),
      slices: [.branch])
    let staleOutcome = await store.completeRefresh(
      request: stale,
      result: .success(task2StoreSnapshot(branchName: "stale")),
      slices: [.branch])

    let model = try #require(await store.model(for: "/repo"))
    #expect(model.currentSnapshot.branch.isDetached)
    #expect(model.currentSnapshot.branch.detachedHeadOID == String(repeating: "b", count: 40))
    #expect(model.currentSnapshot.workingTree.changedFiles.map(\.path) == ["kept.txt"])
    #expect(model.currentSnapshot.configuredRemoteNames.isEmpty)
    #expect(staleOutcome.error?.code == .staleResult)
  }
}

private func task2StoreSnapshot(
  branchName: String?,
  detachedOID: String? = nil,
  ahead: Int = 0,
  behind: Int = 0,
  remotes: [GitRemoteName] = []
) -> GitRepositorySnapshot {
  GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: "/repo"),
    displayName: "repo",
    branch: GitBranchSnapshot(
      currentName: branchName,
      aheadCount: ahead,
      behindCount: behind,
      isDetached: branchName == nil,
      detachedHeadOID: detachedOID),
    configuredRemoteNames: remotes,
    availability: GitRepositoryAvailability(state: .available))
}
