import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitBranchUpstreamMutationSwiftPMTests")
struct GitBranchUpstreamMutationSwiftPMTests {
  @Test
  func fastForwardsTheCurrentBranchAndItsWorkingTree() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let tip = try repo.makeBehindBranch("topic")
    try repo.switchTo("topic")

    let result = await repo.fastForward("topic")

    #expect(result.succeeded)
    #expect(try repo.objectID("refs/heads/topic") == tip)
    #expect(try repo.read("tip.txt") == "tip\n")
  }

  @Test
  func fastForwardsANonCurrentBranchWithoutMovingHeadOrTouchingTheWorkingTree() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let main = try repo.objectID("refs/heads/main")
    let tip = try repo.makeBehindBranch("topic")

    let result = await repo.fastForward("topic")

    #expect(result.succeeded)
    #expect(try repo.objectID("refs/heads/topic") == tip)
    #expect(try repo.currentBranch() == "main")
    #expect(try repo.objectID("refs/heads/main") == main)
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("tip.txt").path))
  }

  @Test
  func refusesWhatCannotFastForwardAndLeavesTheBranchAlone() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    _ = try repo.makeBehindBranch("behind")
    let local = try repo.makeAheadAndDivergedBranches()
    try repo.track("uptodate", at: try repo.objectID("refs/heads/main"), createBranch: true)
    try repo.track("gone", at: try repo.objectID("refs/heads/main"), createBranch: true)
    try repo.git(["update-ref", "-d", "refs/remotes/origin/gone"])
    try repo.branch("untracked")

    for (name, code) in [
      ("ahead", "git_branch_fast_forward_not_needed"),
      ("uptodate", "git_branch_fast_forward_not_needed"),
      ("diverged", "git_branch_fast_forward_diverged"),
      ("gone", "git_branch_upstream_gone"),
      ("untracked", "git_branch_upstream_missing"),
      ("missing", "git_branch_ref_missing"),
    ] {
      let before = try? repo.objectID("refs/heads/\(name)")
      let result = await repo.fastForward(name)

      #expect(!result.commandStarted, "\(name)")
      #expect(result.diagnosticCode == code, "\(name)")
      let after = try? repo.objectID("refs/heads/\(name)")
      #expect(after == before, "\(name)")
    }
    #expect(try repo.objectID("refs/heads/ahead") == local)
    #expect(try repo.objectID("refs/heads/diverged") == local)
  }

  @Test
  func rawFetchIntoABranchRefusesNonFastForwardWithoutForce() throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let local = try repo.makeAheadAndDivergedBranches()

    let result = repo.gitResult([
      "fetch", ".", "refs/remotes/origin/diverged:refs/heads/diverged",
    ])

    #expect(result.status != 0)
    #expect(result.stderr.contains("non-fast-forward"))
    #expect(try repo.objectID("refs/heads/diverged") == local)
  }

  @Test
  func refusesABranchCheckedOutInAnotherWorktree() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    _ = try repo.makeBehindBranch("topic")
    let before = try repo.objectID("refs/heads/topic")
    let worktree = repo.root.deletingLastPathComponent()
      .appendingPathComponent("ibudo-linked-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: worktree) }
    try repo.git(["worktree", "add", worktree.path, "topic"])

    let result = await repo.fastForward("topic")

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_other_worktree")
    #expect(try repo.objectID("refs/heads/topic") == before)
  }

  @Test
  func setsTheUpstreamToAnExactRemoteTrackingRef() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.track("topic", at: try repo.objectID("refs/heads/main"), createBranch: true)
    try repo.branch("feature")

    let result = await repo.setUpstream("feature", to: "refs/remotes/origin/topic")

    #expect(result.succeeded)
    #expect(try repo.upstream("feature") == "refs/remotes/origin/topic")
  }

  @Test
  func refusesAnUpstreamThatDoesNotExistOrHasNoConfiguredRemote() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("origin")
    try repo.branch("feature")

    let missing = await repo.setUpstream("feature", to: "refs/remotes/origin/nope")
    let unconfigured = await repo.setUpstream("feature", to: "refs/remotes/stranger/topic")

    #expect(!missing.commandStarted)
    #expect(missing.diagnosticCode == "git_branch_ref_missing")
    #expect(!unconfigured.commandStarted)
    #expect(unconfigured.diagnosticCode == "git_branch_remote_identity_ambiguous")
    #expect(try repo.upstream("feature") == "")
  }

  @Test
  func unsetsTheUpstreamEvenWhenItIsGone() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let main = try repo.objectID("refs/heads/main")
    try repo.track("live", at: main, createBranch: true)
    try repo.track("gone", at: main, createBranch: true)
    try repo.git(["update-ref", "-d", "refs/remotes/origin/gone"])

    let live = await repo.unsetUpstream("live")
    let gone = await repo.unsetUpstream("gone")
    let none = await repo.unsetUpstream("live")

    #expect(live.succeeded)
    #expect(gone.succeeded)
    #expect(try repo.upstream("live") == "")
    #expect(try repo.upstream("gone") == "")
    #expect(!none.commandStarted)
    #expect(none.diagnosticCode == "git_branch_upstream_missing")
  }

  @Test
  func parsesEveryRealUpstreamTrackState() throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let main = try repo.objectID("refs/heads/main")
    _ = try repo.makeBehindBranch("behind")
    _ = try repo.makeAheadAndDivergedBranches()
    try repo.track("uptodate", at: main, createBranch: true)
    try repo.track("gone", at: main, createBranch: true)
    try repo.git(["update-ref", "-d", "refs/remotes/origin/gone"])
    try repo.branch("untracked")

    let output = try repo.gitString([
      "for-each-ref", "--format=\(GitParseFormat.branchForEachRefFormat)", "refs/heads",
    ])
    let entries = try GitBranchParser.parseBranches(
      Data(output.utf8), repoRoot: repo.root.path, configuredRemoteNames: ["origin"]
    ).get()
    let tracks = Dictionary(uniqueKeysWithValues: entries.map { ($0.displayName, $0.upstreamTrack) })

    #expect(tracks["uptodate"] == .upToDate)
    #expect(tracks["behind"] == .behind(1))
    #expect(tracks["ahead"] == .ahead(1))
    #expect(tracks["diverged"] == .diverged(ahead: 1, behind: 1))
    #expect(tracks["gone"] == .gone)
    #expect(tracks["untracked"] == .some(nil))
    #expect(tracks["main"] == .some(nil))
  }
}

extension BranchMutationRepository {
  /// Points `refs/remotes/origin/<branch>` at `oid` and makes the local branch track it.
  func track(_ branch: String, at oid: String, createBranch: Bool = false) throws {
    if createBranch { try self.branch(branch) }
    try configureRemote("origin")
    try git(["update-ref", "refs/remotes/origin/\(branch)", oid])
    try git(["branch", "--set-upstream-to=refs/remotes/origin/\(branch)", branch])
  }

  /// A local branch at `main` whose upstream is one commit ahead; returns that commit.
  func makeBehindBranch(_ name: String) throws -> String {
    let tip = try commitOnDetachedFile("tip.txt", "tip\n")
    try switchTo("main")
    try track(name, at: tip, createBranch: true)
    return tip
  }

  /// `ahead` is one commit past its upstream; `diverged` and its upstream each have their own commit.
  /// Both local branches sit at the returned commit.
  func makeAheadAndDivergedBranches() throws -> String {
    let main = try objectID("refs/heads/main")
    let local = try commitOnDetachedFile("local.txt", "local\n")
    try switchTo("main")
    let remote = try commitOnDetachedFile("remote.txt", "remote\n")
    try switchTo("main")
    try git(["branch", "ahead", local])
    try track("ahead", at: main)
    try git(["branch", "diverged", local])
    try track("diverged", at: remote)
    return local
  }

  func fastForward(_ name: String) async -> GitBranchMutationResult {
    await service.fastForwardBranch(
      repoRoot: root.path,
      target: GitLocalBranchTarget(repositoryID: repositoryID, fullRefName: "refs/heads/\(name)"),
      operationID: GitOperationID("ff-\(name)")
    )
  }

  func setUpstream(_ name: String, to upstream: String) async -> GitBranchMutationResult {
    await service.setBranchUpstream(
      repoRoot: root.path,
      target: GitSetBranchUpstreamTarget(
        repositoryID: repositoryID, fullRefName: "refs/heads/\(name)",
        upstreamFullRefName: upstream),
      operationID: GitOperationID("set-\(name)")
    )
  }

  func unsetUpstream(_ name: String) async -> GitBranchMutationResult {
    await service.unsetBranchUpstream(
      repoRoot: root.path,
      target: GitLocalBranchTarget(repositoryID: repositoryID, fullRefName: "refs/heads/\(name)"),
      operationID: GitOperationID("unset-\(name)")
    )
  }
}
