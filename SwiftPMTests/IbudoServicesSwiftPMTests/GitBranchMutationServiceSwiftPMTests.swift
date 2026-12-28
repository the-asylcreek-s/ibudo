import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitBranchMutationServiceSwiftPMTests", .serialized)
struct GitBranchMutationServiceSwiftPMTests {
  @Test
  func switchesExactLocalBranchAndCarriesCompatibleDirtyChanges() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.write("dirty.txt", "local\n")

    let result = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("switch")
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "feature")
    #expect(try repo.read("dirty.txt") == "local\n")
    #expect(result.refreshDomains == [.branch, .status, .history])
  }

  @Test
  func switchesAndDeletesExactDashPrefixedLocalRefWithoutOptionInterpretation() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.git(["update-ref", "refs/heads/-danger", "HEAD"])
    let objectID = try GitObjectID(repo.objectID("refs/heads/-danger"))
    let target = GitLocalBranchTarget(
      repositoryID: repo.repositoryID,
      fullRefName: "refs/heads/-danger"
    )

    let switched = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: target,
      operationID: GitOperationID("switch-dash")
    )
    #expect(switched.succeeded)
    #expect(try repo.currentBranch() == "-danger")

    try repo.switchTo("main")
    let deleted = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: target.fullRefName,
        objectID: objectID
      ),
      operationID: GitOperationID("delete-dash")
    )

    #expect(deleted.succeeded)
    #expect(!(try repo.refExists(target.fullRefName)))
  }

  @Test
  func unsafeDirtySwitchIsRefusedAfterCommandStartsWithoutLosingData() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.switchTo("feature")
    try repo.write("tracked.txt", "feature\n")
    try repo.commitAll("feature")
    try repo.switchTo("main")
    try repo.write("tracked.txt", "local\n")

    let result = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("unsafe-switch")
    )

    #expect(result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_switch_dirty")
    #expect(try repo.currentBranch() == "main")
    #expect(try repo.read("tracked.txt") == "local\n")
  }

  @Test
  func createsFromAttachedAndDetachedHead() async throws {
    let attached = try BranchMutationRepository()
    defer { attached.remove() }
    let attachedHead = try attached.objectID("HEAD")

    let attachedResult = await attached.service.createBranch(
      repoRoot: attached.root.path,
      target: GitCreateBranchTarget(repositoryID: attached.repositoryID, name: "created"),
      operationID: GitOperationID("create-attached")
    )

    #expect(attachedResult.succeeded)
    #expect(try attached.currentBranch() == "created")
    #expect(try attached.objectID("HEAD") == attachedHead)

    let detached = try BranchMutationRepository()
    defer { detached.remove() }
    let detachedHead = try detached.objectID("HEAD")
    try detached.git(["checkout", "--detach", detachedHead])

    let detachedResult = await detached.service.createBranch(
      repoRoot: detached.root.path,
      target: GitCreateBranchTarget(repositoryID: detached.repositoryID, name: "detached-created"),
      operationID: GitOperationID("create-detached")
    )

    #expect(detachedResult.succeeded)
    #expect(try detached.currentBranch() == "detached-created")
    #expect(try detached.objectID("HEAD") == detachedHead)
  }

  @Test(
    arguments: [
      ("", "git_branch_name_empty"),
      (" feature", "git_branch_name_leading_whitespace"),
      ("feature ", "git_branch_name_trailing_whitespace"),
      ("@{-1}", "git_branch_name_shorthand"),
      ("bad..name", "git_branch_name_invalid"),
    ])
  func rejectsInvalidExplicitNamesWithoutMutation(name: String, code: String) async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    if name == "@{-1}" {
      try repo.branch("previous")
      try repo.switchTo("previous")
      try repo.switchTo("main")
    }
    let original = try repo.currentBranch()

    let result = await repo.service.createBranch(
      repoRoot: repo.root.path,
      target: GitCreateBranchTarget(repositoryID: repo.repositoryID, name: name),
      operationID: GitOperationID("invalid-\(code)")
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == code)
    #expect(try repo.currentBranch() == original)
  }

  @Test
  func rejectsCreateAndRenameCollisionsWithoutMutation() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("taken")

    let create = await repo.service.createBranch(
      repoRoot: repo.root.path,
      target: GitCreateBranchTarget(repositoryID: repo.repositoryID, name: "taken"),
      operationID: GitOperationID("create-collision")
    )
    let rename = await repo.service.renameCurrentBranch(
      repoRoot: repo.root.path,
      target: GitRenameCurrentBranchTarget(
        repositoryID: repo.repositoryID,
        currentFullRefName: "refs/heads/main",
        newName: "taken"
      ),
      operationID: GitOperationID("rename-collision")
    )

    #expect(!create.commandStarted)
    #expect(!rename.commandStarted)
    #expect(create.diagnosticCode == "git_branch_name_collision")
    #expect(rename.diagnosticCode == "git_branch_name_collision")
    #expect(try repo.currentBranch() == "main")
  }

  @Test
  func rejectsHierarchicalDestinationCollisionsAcrossNameCreatingFlows() async throws {
    let createRepo = try BranchMutationRepository()
    defer { createRepo.remove() }
    try createRepo.branch("foo")
    let create = await createRepo.service.createBranch(
      repoRoot: createRepo.root.path,
      target: GitCreateBranchTarget(repositoryID: createRepo.repositoryID, name: "foo/bar"),
      operationID: GitOperationID("create-parent-collision")
    )

    let renameRepo = try BranchMutationRepository()
    defer { renameRepo.remove() }
    try renameRepo.branch("foo/bar")
    let rename = await renameRepo.service.renameCurrentBranch(
      repoRoot: renameRepo.root.path,
      target: GitRenameCurrentBranchTarget(
        repositoryID: renameRepo.repositoryID,
        currentFullRefName: "refs/heads/main",
        newName: "foo"
      ),
      operationID: GitOperationID("rename-child-collision")
    )

    let remoteRepo = try BranchMutationRepository()
    defer { remoteRepo.remove() }
    try remoteRepo.configureRemote("upstream")
    try remoteRepo.git(["update-ref", "refs/remotes/upstream/topic", "HEAD"])
    try remoteRepo.branch("foo/bar")
    let remote = await remoteRepo.service.checkoutRemoteBranch(
      repoRoot: remoteRepo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: remoteRepo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "foo"
      ),
      operationID: GitOperationID("remote-child-collision")
    )

    for result in [create, rename, remote] {
      #expect(!result.commandStarted)
      #expect(result.diagnosticCode == "git_branch_name_collision")
    }
    #expect(try createRepo.currentBranch() == "main")
    #expect(try renameRepo.currentBranch() == "main")
    #expect(try remoteRepo.currentBranch() == "main")
  }

  @Test
  func renamesOnlyTheCapturedCurrentBranch() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }

    let result = await repo.service.renameCurrentBranch(
      repoRoot: repo.root.path,
      target: GitRenameCurrentBranchTarget(
        repositoryID: repo.repositoryID,
        currentFullRefName: "refs/heads/main",
        newName: "renamed"
      ),
      operationID: GitOperationID("rename")
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "renamed")
    #expect(!(try repo.refExists("refs/heads/main")))

    let stale = await repo.service.renameCurrentBranch(
      repoRoot: repo.root.path,
      target: GitRenameCurrentBranchTarget(
        repositoryID: repo.repositoryID,
        currentFullRefName: "refs/heads/main",
        newName: "other"
      ),
      operationID: GitOperationID("stale-rename")
    )
    #expect(!stale.commandStarted)
    #expect(stale.diagnosticCode == "git_branch_current_changed")
  }

  @Test
  func deletesMergedBranchButRefusesCurrentUnmergedAndChangedTargets() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("merged")
    let mergedID = try repo.objectID("refs/heads/merged")

    let merged = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/merged",
        objectID: try GitObjectID(mergedID)
      ),
      operationID: GitOperationID("delete-merged")
    )
    #expect(merged.succeeded)
    #expect(!(try repo.refExists("refs/heads/merged")))

    let replay = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/merged",
        objectID: try GitObjectID(mergedID)
      ),
      operationID: GitOperationID("delete-replay")
    )
    #expect(!replay.commandStarted)
    #expect(replay.diagnosticCode == "git_branch_ref_missing")

    let current = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/main",
        objectID: try GitObjectID(repo.objectID("main"))
      ),
      operationID: GitOperationID("delete-current")
    )
    #expect(!current.commandStarted)
    #expect(current.diagnosticCode == "git_branch_delete_current")

    try repo.branch("unmerged")
    try repo.switchTo("unmerged")
    try repo.write("unmerged.txt", "new\n")
    try repo.commitAll("unmerged")
    let unmergedID = try repo.objectID("HEAD")
    try repo.switchTo("main")

    let unmerged = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/unmerged",
        objectID: try GitObjectID(unmergedID)
      ),
      operationID: GitOperationID("delete-unmerged")
    )
    #expect(unmerged.commandStarted)
    #expect(unmerged.diagnosticCode == "git_branch_delete_unmerged")
    #expect(try repo.refExists("refs/heads/unmerged"))

    let changed = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/unmerged",
        objectID: try GitObjectID(String(repeating: "0", count: 40))
      ),
      operationID: GitOperationID("delete-changed")
    )
    #expect(!changed.commandStarted)
    #expect(changed.diagnosticCode == "git_branch_delete_target_changed")
    #expect(try repo.refExists("refs/heads/unmerged"))
  }

  @Test
  func refusesBranchCheckedOutInAnotherWorktree() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("linked")
    let worktree = repo.root.deletingLastPathComponent()
      .appendingPathComponent("ibudo-linked-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: worktree) }
    try repo.git(["worktree", "add", worktree.path, "linked"])
    let linkedID = try repo.objectID("refs/heads/linked")

    let switched = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/linked"
      ),
      operationID: GitOperationID("switch-linked")
    )
    let deleted = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/linked",
        objectID: try GitObjectID(linkedID)
      ),
      operationID: GitOperationID("delete-linked")
    )

    #expect(!switched.commandStarted)
    #expect(!deleted.commandStarted)
    #expect(switched.diagnosticCode == "git_branch_other_worktree")
    #expect(deleted.diagnosticCode == "git_branch_other_worktree")
  }

  @Test
  func checksOutExactRemoteRefWithDirectTrackingAcrossDuplicateRemoteNames() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let first = try repo.commitOnDetachedFile("first.txt", "first\n")
    let second = try repo.commitOnDetachedFile("second.txt", "second\n")
    try repo.switchTo("main")
    try repo.configureRemote("origin")
    try repo.configureRemote("upstream")
    try repo.git(["update-ref", "refs/remotes/origin/topic", first])
    try repo.git(["update-ref", "refs/remotes/upstream/topic", second])

    let result = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("checkout-remote")
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "topic")
    #expect(try repo.objectID("HEAD") == second)
    #expect(try repo.upstream("topic") == "refs/remotes/upstream/topic")
  }

  @Test
  func checksOutSlashContainingConfiguredRemoteWithDerivedLocalName() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("team/origin")
    try repo.git(["update-ref", "refs/remotes/team/origin/feature", "HEAD"])

    let result = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/team/origin/feature",
        localName: "feature"
      ),
      operationID: GitOperationID("checkout-slash-remote")
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "feature")
    #expect(try repo.upstream("feature") == "refs/remotes/team/origin/feature")
  }

  @Test
  func checksOutARemoteBranchThatASingleBranchCloneCannotTrack() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    let topic = try repo.commitOnDetachedFile("topic.txt", "topic\n")
    try repo.switchTo("main")
    try repo.git(["remote", "add", "-t", "main", "origin", "https://example.com/origin.git"])
    try repo.git(["update-ref", "refs/remotes/origin/topic", topic])

    let result = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/origin/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("checkout-single-branch")
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "topic")
    #expect(try repo.objectID("HEAD") == topic)
    #expect(try repo.gitString(["status", "--porcelain"]).isEmpty)
    #expect(try repo.upstream("topic") == "")
  }

  @Test
  func finishesARemoteBranchCheckoutWhenTheRepositoryStopsBeingFollowed() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("origin")
    try repo.git(["update-ref", "refs/remotes/origin/topic", "HEAD"])
    let followedUntilTheSwitch = BranchAuthorizationSequence([true, true])

    let result = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/origin/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("checkout-unfollowed"),
      authorization: { await followedUntilTheSwitch.authorize() }
    )

    #expect(result.succeeded)
    #expect(try repo.currentBranch() == "topic")
    #expect(try repo.upstream("topic") == "refs/remotes/origin/topic")
  }

  @Test
  func refusesAmbiguousConfiguredRemoteIdentityBeforeMutation() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("team")
    try repo.configureRemote("team/origin")
    try repo.git(["update-ref", "refs/remotes/team/origin/feature", "HEAD"])

    let result = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/team/origin/feature",
        localName: "feature"
      ),
      operationID: GitOperationID("checkout-ambiguous-remote")
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_remote_identity_ambiguous")
    #expect(try repo.currentBranch() == "main")
    #expect(!(try repo.refExists("refs/heads/feature")))
  }

  @Test
  func remoteDerivedNameRoutesOnlyExactSameUpstreamAndDetectsConflicts() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("upstream")
    try repo.git(["update-ref", "refs/remotes/upstream/topic", "HEAD"])
    try repo.git(["branch", "other"])
    try repo.git([
      "config", "branch.other.remote", "upstream",
    ])
    try repo.git([
      "config", "branch.other.merge", "refs/heads/topic",
    ])

    let created = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("remote-free-derived")
    )
    #expect(created.succeeded)
    #expect(try repo.currentBranch() == "topic")

    try repo.switchTo("main")
    let routed = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("remote-same-upstream")
    )
    #expect(routed.succeeded)
    #expect(try repo.currentBranch() == "topic")

    try repo.switchTo("main")
    try repo.git(["branch", "conflict"])
    let conflict = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "conflict"
      ),
      operationID: GitOperationID("remote-conflict")
    )
    #expect(!conflict.commandStarted)
    #expect(conflict.diagnosticCode == "git_branch_name_collision")
  }

  @Test
  func refusesSymbolicRemoteHeadAndWrongKindLocalTargetWithoutMutation() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.configureRemote("upstream")
    try repo.git(["update-ref", "refs/remotes/upstream/topic", "HEAD"])
    try repo.git([
      "symbolic-ref", "refs/remotes/upstream/HEAD", "refs/remotes/upstream/topic",
    ])

    let symbolic = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/HEAD",
        localName: "topic"
      ),
      operationID: GitOperationID("symbolic-remote")
    )
    let wrongKind = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/remotes/upstream/topic"
      ),
      operationID: GitOperationID("wrong-kind")
    )

    #expect(!symbolic.commandStarted)
    #expect(!wrongKind.commandStarted)
    #expect(symbolic.diagnosticCode == "git_branch_remote_symbolic")
    #expect(wrongKind.diagnosticCode == "git_branch_ref_wrong_kind")
    #expect(try repo.currentBranch() == "main")
    #expect(!(try repo.refExists("refs/heads/topic")))
  }

  @Test
  func repositoryDisappearanceDuringFinalPreflightStartsNoMutation() async throws {
    let repo = try BranchMutationRepository()
    try repo.branch("feature")
    let root = repo.root.path
    let repositoryID = repo.repositoryID
    repo.remove()

    let result = await repo.service.switchBranch(
      repoRoot: root,
      target: GitLocalBranchTarget(
        repositoryID: repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("missing-repository")
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_repository_unavailable")
  }

  @Test
  func repositoryDisappearanceDuringLaterPreflightStartsNoMutation() async {
    let runner = RepositoryDisappearingPreflightRunner()
    let service = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )

    let result = await service.switchBranch(
      repoRoot: "/repo",
      target: GitLocalBranchTarget(
        repositoryID: GitRepositoryID(root: "/repo"),
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("disappearing-preflight")
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_repository_unavailable")
    if case .refused(let error) = result {
      #expect(error.code == .repoUnavailable)
    } else {
      Issue.record("Expected a preflight refusal")
    }
    #expect(await runner.mutationArguments.isEmpty)
  }

  @Test
  func repositoryDisappearanceDuringNameValidationStartsNoMutation() async {
    let runner = RepositoryDisappearingAtNameValidationRunner()
    let service = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )

    let result = await service.createBranch(
      repoRoot: "/repo",
      target: GitCreateBranchTarget(
        repositoryID: GitRepositoryID(root: "/repo"),
        name: "feature"
      ),
      operationID: GitOperationID("disappearing-name-validation")
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_repository_unavailable")
    #expect(await runner.mutationArguments.isEmpty)
  }

  @Test
  func everyBranchRequestDisablesLazyFetchAndUsesStableLocale() async throws {
    let runner = LocalizedRecordingGitRunner()
    let repo = try BranchMutationRepository(commandRunner: runner)
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.branch("delete-me")
    try repo.configureRemote("upstream")
    try repo.git(["update-ref", "refs/remotes/upstream/topic", "HEAD"])

    _ = await repo.service.switchBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("environment-switch")
    )
    _ = await repo.service.createBranch(
      repoRoot: repo.root.path,
      target: GitCreateBranchTarget(repositoryID: repo.repositoryID, name: "created"),
      operationID: GitOperationID("environment-create")
    )
    _ = await repo.service.renameCurrentBranch(
      repoRoot: repo.root.path,
      target: GitRenameCurrentBranchTarget(
        repositoryID: repo.repositoryID,
        currentFullRefName: "refs/heads/created",
        newName: "renamed"
      ),
      operationID: GitOperationID("environment-rename")
    )
    try repo.switchTo("main")
    _ = await repo.service.checkoutRemoteBranch(
      repoRoot: repo.root.path,
      target: GitRemoteBranchCheckoutTarget(
        repositoryID: repo.repositoryID,
        remoteFullRefName: "refs/remotes/upstream/topic",
        localName: "topic"
      ),
      operationID: GitOperationID("environment-remote")
    )
    try repo.switchTo("main")
    _ = await repo.service.deleteBranch(
      repoRoot: repo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: repo.repositoryID,
        fullRefName: "refs/heads/delete-me",
        objectID: try GitObjectID(repo.objectID("refs/heads/delete-me"))
      ),
      operationID: GitOperationID("environment-delete")
    )

    let requests = await runner.requests
    #expect(!requests.isEmpty)
    #expect(requests.allSatisfy { $0.environmentOverrides["GIT_NO_LAZY_FETCH"] == "1" })
    #expect(requests.allSatisfy { $0.environmentOverrides["LC_ALL"] == "C" })
    #expect(
      Set(requests.compactMap(\.arguments.first)).isSuperset(of: [
        "branch", "check-ref-format", "for-each-ref", "rev-parse", "show-ref", "switch",
        "symbolic-ref",
      ]))
  }

  @Test
  func stableLocaleKeepsActionableGitFailureClassifications() async throws {
    let dirtyRunner = LocalizedRecordingGitRunner()
    let dirtyRepo = try BranchMutationRepository(commandRunner: dirtyRunner)
    defer { dirtyRepo.remove() }
    try dirtyRepo.branch("feature")
    try dirtyRepo.switchTo("feature")
    try dirtyRepo.write("tracked.txt", "feature\n")
    try dirtyRepo.commitAll("feature")
    try dirtyRepo.switchTo("main")
    try dirtyRepo.write("tracked.txt", "local\n")
    let dirty = await dirtyRepo.service.switchBranch(
      repoRoot: dirtyRepo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: dirtyRepo.repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("localized-dirty")
    )

    let unmergedRunner = LocalizedRecordingGitRunner()
    let unmergedRepo = try BranchMutationRepository(commandRunner: unmergedRunner)
    defer { unmergedRepo.remove() }
    try unmergedRepo.branch("unmerged")
    try unmergedRepo.switchTo("unmerged")
    try unmergedRepo.write("unmerged.txt", "new\n")
    try unmergedRepo.commitAll("unmerged")
    let unmergedID = try GitObjectID(unmergedRepo.objectID("HEAD"))
    try unmergedRepo.switchTo("main")
    let unmerged = await unmergedRepo.service.deleteBranch(
      repoRoot: unmergedRepo.root.path,
      target: GitLocalBranchDeleteTarget(
        repositoryID: unmergedRepo.repositoryID,
        fullRefName: "refs/heads/unmerged",
        objectID: unmergedID
      ),
      operationID: GitOperationID("localized-unmerged")
    )

    let lockRunner = LocalizedRecordingGitRunner()
    let lockRepo = try BranchMutationRepository(commandRunner: lockRunner)
    defer { lockRepo.remove() }
    try lockRepo.branch("feature")
    let lockURL = lockRepo.root.appendingPathComponent(".git/index.lock")
    try Data().write(to: lockURL)
    let locked = await lockRepo.service.switchBranch(
      repoRoot: lockRepo.root.path,
      target: GitLocalBranchTarget(
        repositoryID: lockRepo.repositoryID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("localized-lock")
    )
    try FileManager.default.removeItem(at: lockURL)

    let missingRunner = LocalizedRecordingGitRunner()
    let missingRepo = try BranchMutationRepository(commandRunner: missingRunner)
    try missingRepo.branch("feature")
    let missingRoot = missingRepo.root.path
    let missingID = missingRepo.repositoryID
    missingRepo.remove()
    let missing = await missingRepo.service.switchBranch(
      repoRoot: missingRoot,
      target: GitLocalBranchTarget(
        repositoryID: missingID,
        fullRefName: "refs/heads/feature"
      ),
      operationID: GitOperationID("localized-missing")
    )

    #expect(dirty.commandStarted && dirty.diagnosticCode == "git_branch_switch_dirty")
    #expect(unmerged.commandStarted && unmerged.diagnosticCode == "git_branch_delete_unmerged")
    #expect(locked.commandStarted && locked.diagnosticCode == "git_branch_lock")
    #expect(
      !missing.commandStarted && missing.diagnosticCode == "git_branch_repository_unavailable")
  }

  @Test
  func aFailedSwitchCarriesGitsRedactedReason() async {
    let stderr = "error: the hook refused the switch: token=hunter2\n"
    let service = GitRepositoryMutationService(
      commandRunner: BranchMutationFailureRunner(
        mutationResult: GitCommandResult(
          stdout: Data(), stderr: Data(stderr.utf8), exitCode: 1,
          commandSummary: "git switch repo=repo", stderrPreview: stderr)),
      operationQueue: GitOperationQueue())

    let result = await service.switchBranch(
      repoRoot: "/repo",
      target: GitLocalBranchTarget(
        repositoryID: GitRepositoryID(root: "/repo"), fullRefName: "refs/heads/feature"),
      operationID: GitOperationID("refused-by-hook"))

    guard case .commandStarted(.failed(let error), _) = result else {
      Issue.record("Expected a failed command, got \(result)")
      return
    }
    #expect(error.message.hasPrefix("error: the hook refused the switch: token="))
    #expect(!error.message.contains("hunter2"))
  }

  @Test
  func classifiesStartedLockTimeoutAndCancellationWithoutRetry() async {
    let failures = [
      (
        GitCommandResult(
          stdout: Data(),
          stderr: Data("fatal: cannot lock ref".utf8),
          exitCode: 128,
          commandSummary: "git switch repo=repo",
          stderrPreview: "fatal: cannot lock ref"
        ),
        "git_branch_lock"
      ),
      (
        GitCommandResult(
          stdout: Data(),
          stderr: Data(),
          exitCode: 1,
          commandSummary: "git switch repo=repo",
          timedOut: true
        ),
        "git_branch_timeout"
      ),
      (
        GitCommandResult(
          stdout: Data(),
          stderr: Data(),
          exitCode: 1,
          commandSummary: "git switch repo=repo",
          cancelled: true
        ),
        "git_branch_cancelled"
      ),
    ]

    for (failure, expectedCode) in failures {
      let runner = BranchMutationFailureRunner(mutationResult: failure)
      let service = GitRepositoryMutationService(
        commandRunner: runner,
        operationQueue: GitOperationQueue()
      )
      let result = await service.switchBranch(
        repoRoot: "/repo",
        target: GitLocalBranchTarget(
          repositoryID: GitRepositoryID(root: "/repo"),
          fullRefName: "refs/heads/feature"
        ),
        operationID: GitOperationID(expectedCode)
      )

      #expect(result.commandStarted)
      #expect(result.diagnosticCode == expectedCode)
      #expect(await runner.mutationCount == 1)
    }
  }

  @Test
  func staleRepositoryAuthorizationAndMissingRefsRunNoMutationCommand() async throws {
    let runner = BranchRecordingCommandRunner()
    let service = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )
    let repositoryID = GitRepositoryID(root: "/repo")
    let target = GitLocalBranchTarget(
      repositoryID: repositoryID,
      fullRefName: "refs/heads/missing"
    )

    let unauthorized = await service.switchBranch(
      repoRoot: "/repo",
      target: target,
      operationID: GitOperationID("unauthorized"),
      authorization: { false }
    )
    let missing = await service.switchBranch(
      repoRoot: "/repo",
      target: target,
      operationID: GitOperationID("missing")
    )

    #expect(!unauthorized.commandStarted)
    #expect(!missing.commandStarted)
    #expect(unauthorized.diagnosticCode == "git_branch_authorization_stale")
    #expect(missing.diagnosticCode == "git_branch_ref_missing")
    #expect(await runner.mutationArguments.isEmpty)
  }

  @Test
  func authorizationInvalidatedDuringPreflightRunsNoMutationCommand() async {
    let runner = BranchRecordingCommandRunner()
    let authorization = BranchAuthorizationSequence([true, false])
    let service = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )

    let result = await service.createBranch(
      repoRoot: "/repo",
      target: GitCreateBranchTarget(
        repositoryID: GitRepositoryID(root: "/repo"),
        name: "feature"
      ),
      operationID: GitOperationID("authorization-invalidated-during-preflight"),
      authorization: { await authorization.authorize() }
    )

    #expect(!result.commandStarted)
    #expect(result.diagnosticCode == "git_branch_authorization_stale")
    #expect(await authorization.callCount == 2)
    #expect(await runner.mutationArguments.isEmpty)
  }
}
