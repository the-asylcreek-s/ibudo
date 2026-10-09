import IbudoCore
import Testing

@Suite("GitBranchContractSwiftPMTests")
struct GitBranchContractSwiftPMTests {
  private let repositoryID = GitRepositoryID(root: "/tmp/project")

  @Test
  func branchEntriesPreserveFullRefIdentityAndDuplicateRemoteLeaves() throws {
    let origin = try remote("origin", leaf: "release")
    let upstream = try remote("upstream", leaf: "release")

    #expect(origin.id == GitBranchID(fullRefName: "refs/remotes/origin/release"))
    #expect(upstream.id == GitBranchID(fullRefName: "refs/remotes/upstream/release"))
    #expect(origin.id != upstream.id)
    #expect(origin.localName == "release")
    #expect(origin.remoteQualifiedDisplayName == "origin/release")
    #expect(origin.searchText.contains("refs/remotes/origin/release"))
    #expect(origin.objectID == upstream.objectID)
  }

  @Test
  func goneUpstreamNamesRemainRepresentable() throws {
    let branch = try local(
      "topic",
      upstreamFullRefName: "refs/remotes/origin/deleted-topic",
      upstreamDisplayName: "origin/deleted-topic"
    )

    #expect(branch.upstreamFullRefName == "refs/remotes/origin/deleted-topic")
    #expect(branch.upstreamDisplayName == "origin/deleted-topic")
  }

  @Test
  func derivedLocalStateDistinguishesFreeDirectUpstreamAndConflict() throws {
    let remote = try remote("origin", leaf: "topic")
    let direct = try local("topic", upstreamFullRefName: remote.fullRefName)
    let conflict = try local(
      "topic",
      upstreamFullRefName: "refs/remotes/upstream/topic"
    )

    #expect(GitBranchPolicy.derivedLocalState(for: remote, among: []) == .free)
    #expect(
      GitBranchPolicy.derivedLocalState(for: remote, among: [direct])
        == .sameUpstream(localFullRefName: direct.fullRefName)
    )
    #expect(
      GitBranchPolicy.derivedLocalState(for: remote, among: [conflict])
        == .conflicting(localFullRefName: conflict.fullRefName)
    )
    #expect(GitBranchPolicy.directlyTracks(direct, remote: remote))
    #expect(!GitBranchPolicy.directlyTracks(conflict, remote: remote))
  }

  @Test
  func derivedLocalStateRejectsAncestorAndDescendantNamespaceCollisions() throws {
    let remoteBranch = try remote("origin", leaf: "foo")
    let descendant = try local("foo/bar")

    #expect(
      GitBranchPolicy.derivedLocalState(for: remoteBranch, among: [descendant])
        == .conflicting(localFullRefName: descendant.fullRefName)
    )

    let nestedRemote = try remote("origin", leaf: "foo/bar")
    let ancestor = try local("foo")

    #expect(
      GitBranchPolicy.derivedLocalState(for: nestedRemote, among: [ancestor])
        == .conflicting(localFullRefName: ancestor.fullRefName)
    )
  }

  @Test
  func explicitNameValidationPreservesInputAndDistinguishesFailures() {
    let existing = Set(["refs/heads/main"])

    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "",
        authoritativeResult: .failed,
        existingFullRefs: existing
      ) == .empty
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        " topic",
        authoritativeResult: .accepted(emittedName: " topic"),
        existingFullRefs: existing
      )
        == .leadingWhitespace
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "topic ",
        authoritativeResult: .accepted(emittedName: "topic "),
        existingFullRefs: existing
      )
        == .trailingWhitespace
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-1}topic",
        authoritativeResult: .accepted(emittedName: "previous-topic"),
        existingFullRefs: existing
      )
        == .shorthand
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-1}k",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-}",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-0}",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-00}/topic",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-١}/topic",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@{-1}/.hidden",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "/topic",
        authoritativeResult: .rejected,
        existingFullRefs: existing
      )
        == .invalidGitName
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "@",
        authoritativeResult: .accepted(emittedName: "@"),
        existingFullRefs: existing
      )
        == .valid(name: "@")
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "main",
        authoritativeResult: .accepted(emittedName: "main"),
        existingFullRefs: existing
      )
        == .collision(fullRefName: "refs/heads/main")
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "topic/name",
        authoritativeResult: .accepted(emittedName: "topic/name"),
        existingFullRefs: existing
      )
        == .valid(name: "topic/name")
    )
    #expect(
      GitBranchPolicy.validateExplicitLocalName(
        "topic",
        authoritativeResult: .failed,
        existingFullRefs: existing
      )
        == .validationFailed
    )
  }

  @Test
  func localRowActionMatrixIsExactForCurrentAvailableAndOtherWorktree() throws {
    let current = try local("main", isCurrent: true)
    let available = try local("topic")
    let otherWorktree = try local("linked", checkedOutWorktreePath: "/tmp/linked")
    let snapshot = GitBranchSnapshot(currentName: "main")

    let currentPolicy = GitBranchRowPolicy.policy(
      for: current,
      index: try GitBranchPolicyIndex(branches: [current, available, otherWorktree]),
      status: snapshot,
      repositoryID: repositoryID
    )
    #expect(currentPolicy.availability == .current)
    #expect(currentPolicy.primary == .unavailable)
    #expect(
      currentPolicy.secondary
        == .openRenameCurrentBranchModal(
          GitCurrentBranchTarget(
            repositoryID: repositoryID,
            fullRefName: "refs/heads/main"
          )
        )
    )

    let availablePolicy = GitBranchRowPolicy.policy(
      for: available,
      index: try GitBranchPolicyIndex(branches: [current, available, otherWorktree]),
      status: snapshot,
      repositoryID: repositoryID
    )
    #expect(availablePolicy.availability == .available)
    #expect(
      availablePolicy.primary
        == .switchLocal(
          GitLocalBranchTarget(
            repositoryID: repositoryID,
            fullRefName: "refs/heads/topic"
          )
        )
    )
    #expect(
      availablePolicy.secondary
        == .deleteLocal(
          GitLocalBranchDeleteTarget(
            repositoryID: repositoryID,
            fullRefName: "refs/heads/topic",
            objectID: available.objectID
          )
        )
    )

    let linkedPolicy = GitBranchRowPolicy.policy(
      for: otherWorktree,
      index: try GitBranchPolicyIndex(branches: [current, available, otherWorktree]),
      status: snapshot,
      repositoryID: repositoryID
    )
    #expect(linkedPolicy.availability == .checkedOutInOtherWorktree(path: "/tmp/linked"))
    #expect(linkedPolicy.primary == .unavailable)
    #expect(linkedPolicy.secondary == .none)
  }

  @Test
  func detachedStatusDoesNotTreatBranchListCurrentFlagAsCurrentAuthority() throws {
    let branch = try local("main", isCurrent: true)
    let policy = GitBranchRowPolicy.policy(
      for: branch,
      index: try GitBranchPolicyIndex(branches: [branch]),
      status: GitBranchSnapshot(isDetached: true),
      repositoryID: repositoryID
    )

    #expect(policy.availability == .available)
    #expect(policy.primary.actionID == .switchBranch)
    #expect(policy.secondary.actionID == .deleteBranch)
  }

  @Test
  func remoteRowActionMatrixIsExactForFreeSameUpstreamAndConflict() throws {
    let remote = try remote("origin", leaf: "topic")
    let direct = try local("topic", upstreamFullRefName: remote.fullRefName)
    let conflict = try local("topic", upstreamFullRefName: "refs/remotes/upstream/topic")

    let free = GitBranchRowPolicy.policy(
      for: remote,
      index: try GitBranchPolicyIndex(branches: [remote]),
      status: GitBranchSnapshot(currentName: "main"),
      repositoryID: repositoryID
    )
    #expect(free.availability == .available)
    #expect(
      free.primary
        == .checkoutRemote(
          GitRemoteBranchCheckoutTarget(
            repositoryID: repositoryID,
            remoteFullRefName: remote.fullRefName,
            localName: "topic"
          )
        )
    )
    #expect(
      free.secondary
        == .openCheckoutRemoteBranchModal(
          GitRemoteBranchTarget(
            repositoryID: repositoryID,
            fullRefName: remote.fullRefName,
            proposedLocalName: "topic"
          )
        )
    )

    let same = GitBranchRowPolicy.policy(
      for: remote,
      index: try GitBranchPolicyIndex(branches: [remote, direct]),
      status: GitBranchSnapshot(currentName: "main"),
      repositoryID: repositoryID
    )
    #expect(
      same.primary
        == .switchLocal(
          GitLocalBranchTarget(
            repositoryID: repositoryID,
            fullRefName: direct.fullRefName
          )
        )
    )
    #expect(same.secondary.actionID == .openCheckoutRemoteBranchModal)

    let current = GitBranchRowPolicy.policy(
      for: remote,
      index: try GitBranchPolicyIndex(branches: [remote, direct]),
      status: GitBranchSnapshot(currentName: "topic"),
      repositoryID: repositoryID
    )
    #expect(current.availability == .available)
    #expect(current.primary == .unavailable)
    #expect(current.secondary.actionID == .openCheckoutRemoteBranchModal)

    let occupied = try local(
      "topic",
      upstreamFullRefName: remote.fullRefName,
      checkedOutWorktreePath: "/tmp/linked"
    )
    let otherWorktree = GitBranchRowPolicy.policy(
      for: remote,
      index: try GitBranchPolicyIndex(branches: [remote, occupied]),
      status: GitBranchSnapshot(currentName: "main"),
      repositoryID: repositoryID
    )
    #expect(
      otherWorktree.availability == .checkedOutInOtherWorktree(path: "/tmp/linked")
    )
    #expect(otherWorktree.primary == .unavailable)
    #expect(otherWorktree.secondary.actionID == .openCheckoutRemoteBranchModal)

    let conflicting = GitBranchRowPolicy.policy(
      for: remote,
      index: try GitBranchPolicyIndex(branches: [remote, conflict]),
      status: GitBranchSnapshot(currentName: "main"),
      repositoryID: repositoryID
    )
    #expect(conflicting.availability == .unavailable)
    #expect(conflicting.primary == .unavailable)
    #expect(conflicting.secondary.actionID == .openCheckoutRemoteBranchModal)
  }

  @Test
  func mutationTargetsPreserveRepositoryAndCanonicalFullRefs() throws {
    let objectID = try oid()
    let create = GitCreateBranchTarget(repositoryID: repositoryID, name: "topic")
    let rename = GitRenameCurrentBranchTarget(
      repositoryID: repositoryID,
      currentFullRefName: "refs/heads/main",
      newName: "trunk"
    )
    let delete = GitLocalBranchDeleteTarget(
      repositoryID: repositoryID,
      fullRefName: "refs/heads/topic",
      objectID: objectID
    )

    #expect(create.repositoryID == repositoryID)
    #expect(create.name == "topic")
    #expect(rename.currentFullRefName == "refs/heads/main")
    #expect(rename.newName == "trunk")
    #expect(delete.fullRefName == "refs/heads/topic")
    #expect(delete.objectID == objectID)
    #expect(
      GitBranchActionID.allCases.map(\.rawValue) == [
        "git.create_branch",
        "git.open_rename_current_branch_modal",
        "git.rename_current_branch",
        "git.open_checkout_remote_branch_modal",
        "git.checkout_remote_branch",
        "git.switch_branch",
        "git.delete_branch",
      ])
  }

  private func local(
    _ name: String,
    upstreamFullRefName: String? = nil,
    upstreamDisplayName: String? = nil,
    isCurrent: Bool = false,
    checkedOutWorktreePath: String? = nil
  ) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/heads/\(name)",
      displayName: name,
      kind: .local,
      objectID: try oid(),
      upstreamFullRefName: upstreamFullRefName,
      upstreamDisplayName: upstreamDisplayName,
      isCurrent: isCurrent,
      checkedOutWorktreePath: checkedOutWorktreePath
    )
  }

  private func remote(_ remote: String, leaf: String) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/remotes/\(remote)/\(leaf)",
      displayName: "\(remote)/\(leaf)",
      kind: .remoteTracking,
      objectID: try oid(),
      remoteName: remote
    )
  }

  private func oid() throws -> GitObjectID {
    try GitObjectID("abcdef123456abcdef123456abcdef123456abcd")
  }
}
