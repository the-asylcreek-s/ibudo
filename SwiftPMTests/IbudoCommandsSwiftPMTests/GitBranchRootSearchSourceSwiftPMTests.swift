import IbudoCommands
import IbudoCore
import Testing

struct GitBranchRootSearchSourceSwiftPMTests {
  private let repositoryID = GitRepositoryID(root: "/repo")

  @Test
  func largeSynchronousProjectionPreservesRowsInCancelledTask() async throws {
    let branches = try (0..<1692).map { index in
      try remote(index.isMultiple(of: 2) ? "origin" : "upstream", "topic/\(index)", objectID: "a")
    }
    let source = source(branches: branches)
    let context = context()
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return source.rows(context: context)
    }
    let rows = await task.value
    #expect(rows.map(\.id) == branches.map { "git-branch:\($0.fullRefName)" })
    #expect(rows.allSatisfy { $0.primaryAction.actionID == "git.checkout_remote_branch" })
    #expect(rows.allSatisfy { $0.secondaryActions.first?.actionID == "git.open_checkout_remote_branch_modal" })
    #expect(self.source(branches: []).rows(context: context).isEmpty)
  }

  @Test
  func rowsExposeExactTypedIdentitySearchAndActionPayloads() throws {
    let current = try local(
      "main",
      upstreamFullRefName: "refs/remotes/origin/main"
    )
    let topic = try local("topic", objectID: "b")
    let remote = try remote("origin", "release/nested", objectID: "c")
    let rows = source(
      branches: [current, topic, remote],
      currentName: "main"
    ).rows(context: context())

    #expect(
      rows.map(\.id) == [
        "git-branch:refs/heads/main",
        "git-branch:refs/heads/topic",
        "git-branch:refs/remotes/origin/release/nested",
      ])
    #expect(rows.allSatisfy { $0.kind == .gitBranch })
    #expect(rows.allSatisfy { $0.category == "Git" })
    #expect(rows.allSatisfy { $0.typeLabel == "Branch" })

    let currentRow = try #require(rows.first)
    #expect(currentRow.title == "main")
    #expect(currentRow.primaryAction.actionID == nil)
    #expect(currentRow.primaryAction.enabled == false)
    #expect(
      currentRow.secondaryActions.map(\.title) == ["Pull", "Push", "Unset Upstream", "Rename Branch"])
    #expect(
      currentRow.secondaryActions.last?.payload == [
        "repository_id": .string("/repo"),
        "current_full_ref_name": .string("refs/heads/main"),
      ])

    let topicRow = rows[1]
    #expect(topicRow.primaryAction.title == "Switch Branch")
    #expect(topicRow.primaryAction.actionID == "git.switch_branch")
    #expect(
      topicRow.primaryAction.payload == [
        "repository_id": .string("/repo"),
        "full_ref_name": .string("refs/heads/topic"),
      ])
    #expect(topicRow.secondaryActions.map(\.title) == ["Delete Branch"])
    #expect(
      topicRow.secondaryActions.first?.payload == [
        "repository_id": .string("/repo"),
        "full_ref_name": .string("refs/heads/topic"),
        "object_id": .string(String(repeating: "b", count: 40)),
      ])

    let remoteRow = rows[2]
    #expect(remoteRow.title == "origin/release/nested")
    #expect(remoteRow.primaryAction.title == "Checkout Branch")
    #expect(remoteRow.primaryAction.actionID == "git.checkout_remote_branch")
    #expect(
      remoteRow.primaryAction.payload == [
        "repository_id": .string("/repo"),
        "remote_full_ref_name": .string("refs/remotes/origin/release/nested"),
        "local_name": .string("release/nested"),
      ])
    #expect(
      remoteRow.secondaryActions.map(\.title)
        == ["Checkout Branch As", "Set as Upstream of main", "Delete on Remote"])
    #expect(
      remoteRow.secondaryActions.first?.payload == [
        "repository_id": .string("/repo"),
        "remote_full_ref_name": .string("refs/remotes/origin/release/nested"),
        "proposed_local_name": .string("release/nested"),
      ])

    let engine = RootSearchEngine()
    for query in ["main", "origin/main", "refs/remotes/origin/main"] {
      #expect(
        ids(
          engine.search(
            RootSearchQuery(query), rows: rows, usage: [:], context: context(), limit: 10)
        )
        .contains(currentRow.id))
    }
  }

  @Test
  func duplicateRemoteLeavesPreserveFullIdentity() throws {
    let origin = try remote("origin", "topic", objectID: "a")
    let upstream = try remote("upstream", "topic", objectID: "b")

    let rows = source(branches: [origin, upstream]).rows(context: context())

    #expect(
      rows.map(\.id) == [
        "git-branch:refs/remotes/origin/topic",
        "git-branch:refs/remotes/upstream/topic",
      ])
    #expect(rows.map(\.title) == ["origin/topic", "upstream/topic"])
    #expect(
      rows.compactMap { $0.primaryAction.payload?["remote_full_ref_name"] } == [
        .string("refs/remotes/origin/topic"),
        .string("refs/remotes/upstream/topic"),
      ])
  }

  @Test
  func sharedPolicyMatrixProjectsCurrentWorktreeAndRemoteCollisionExactly() throws {
    let current = try local("main", objectID: "a")
    let occupied = try local(
      "occupied",
      objectID: "b",
      checkedOutWorktreePath: "/worktrees/occupied"
    )
    let linkedRemote = try remote("origin", "linked", objectID: "c")
    let linked = try local(
      "linked",
      objectID: "d",
      upstreamFullRefName: linkedRemote.fullRefName
    )
    let conflictRemote = try remote("origin", "conflict", objectID: "e")
    let conflict = try local("conflict", objectID: "f")

    let rows = source(
      branches: [current, occupied, linked, linkedRemote, conflict, conflictRemote],
      currentName: "main"
    ).rows(context: context())

    let occupiedRow = try #require(rows.first { $0.title == "occupied" })
    #expect(occupiedRow.primaryAction.title == "Open Terminal")
    #expect(occupiedRow.primaryAction.actionID == "terminal.new_pane")
    #expect(occupiedRow.primaryAction.payload == ["cwd": .string("/worktrees/occupied")])
    #expect(occupiedRow.secondaryActions.isEmpty)

    let linkedRow = try #require(rows.first { $0.title == "origin/linked" })
    #expect(linkedRow.primaryAction.actionID == "git.switch_branch")
    #expect(
      linkedRow.primaryAction.payload?["full_ref_name"] == .string("refs/heads/linked")
    )
    #expect(linkedRow.secondaryActions.first?.actionID == "git.open_checkout_remote_branch_modal")

    let conflictRow = try #require(rows.first { $0.title == "origin/conflict" })
    #expect(conflictRow.primaryAction.actionID == nil)
    #expect(conflictRow.primaryAction.enabled == false)
    #expect(
      conflictRow.secondaryActions.first?.actionID == "git.open_checkout_remote_branch_modal"
    )
  }

  @Test
  func unavailablePrimaryActionsExplainWhyInTitleAndSubtitle() throws {
    let main = try local("main", objectID: "a", upstreamFullRefName: "refs/remotes/origin/main")
    let mainRemote = try remote("origin", "main", objectID: "a")
    let occupied = try local(
      "occupied", objectID: "b", checkedOutWorktreePath: "/worktrees/occupied")
    let linkedRemote = try remote("origin", "linked", objectID: "c")
    let linked = try local(
      "linked", objectID: "d", upstreamFullRefName: linkedRemote.fullRefName,
      checkedOutWorktreePath: "/worktrees/linked")
    let conflictRemote = try remote("origin", "conflict", objectID: "e")
    let conflict = try local("conflict", objectID: "f")
    let topic = try local("topic", objectID: "a")

    let rows = source(
      branches: [main, mainRemote, occupied, linked, linkedRemote, conflict, conflictRemote, topic],
      currentName: "main"
    ).rows(context: context())
    let summary = Dictionary(
      uniqueKeysWithValues: rows.map {
        ($0.title, "\($0.primaryAction.title) | \($0.subtitle ?? "")")
      })

    #expect(summary["main"] == "Current Branch | Current branch · origin/main")
    #expect(summary["origin/main"] == "On main | Remote branch · current upstream")
    #expect(summary["occupied"] == "Open Terminal | Checked out in occupied")
    #expect(summary["origin/linked"] == "Open Terminal | Checked out in linked")
    #expect(summary["origin/conflict"] == "Name Taken: Use ⌘K | Remote branch · local name taken")
    #expect(summary["topic"] == "Switch Branch | Local branch")
    for title in ["main", "origin/main", "origin/conflict"] {
      let action = try #require(rows.first { $0.title == title }).primaryAction
      #expect(!action.enabled && action.actionID == nil)
    }
    let reasons = Dictionary(
      uniqueKeysWithValues: rows.map { ($0.title, $0.primaryAction.unavailableReason) })
    #expect(reasons["main"] == "This is the current branch.")
    #expect(reasons["origin/main"] == "The local branch main is already checked out.")
    #expect(reasons["topic"] == .some(nil))
  }

  @Test
  func worktreeNamedLikeTheRepositoryShowsItsParent() throws {
    let occupied = try local("occupied", checkedOutWorktreePath: "/worktrees/a/repo")

    let rows = source(branches: [try local("main"), occupied]).rows(context: context())

    #expect(try #require(rows.last).subtitle == "Checked out in a/repo")
  }

  @Test
  func aWorktreeOfAnSSHRepositoryConnectsItsProfileThere() throws {
    let profile = try SSHProfileEditableDraft(displayName: "host", address: "host.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let occupied = try local("occupied", checkedOutWorktreePath: "/worktrees/occupied")
    let source = GitBranchRootSearchSource(
      repositoryID: GitRepositoryID(
        root: "/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile))),
      branches: [occupied], status: GitBranchSnapshot(currentName: "main"))

    let action = try #require(source.rows(context: context()).first).primaryAction

    #expect(action.actionID == "ssh.connect_profile")
    #expect(
      action.payload == [
        "profile_id": .string(profile.id.uuidString), "cwd": .string("/worktrees/occupied"),
      ])
  }

  @Test
  func localSubtitlesShowTheUpstreamRelation() throws {
    let tracks: [(String, GitBranchUpstreamTrack?)] = [
      ("synced", .upToDate), ("behind", .behind(3)), ("ahead", .ahead(2)),
      ("diverged", .diverged(ahead: 2, behind: 1)), ("gone", .gone), ("unknown", nil),
    ]
    var branches = [try local("main")]
    for (name, track) in tracks {
      branches.append(
        try local(name, upstreamFullRefName: "refs/remotes/origin/main", upstreamTrack: track))
    }
    branches.append(try local("solo"))

    let rows = source(branches: branches).rows(context: context())
    let subtitles = Dictionary(uniqueKeysWithValues: rows.map { ($0.title, $0.subtitle ?? "") })

    #expect(subtitles["synced"] == "origin/main · up to date")
    #expect(subtitles["behind"] == "origin/main · 3 behind")
    #expect(subtitles["ahead"] == "origin/main · 2 ahead")
    #expect(subtitles["diverged"] == "origin/main · 2 ahead, 1 behind")
    #expect(subtitles["gone"] == "upstream gone")
    #expect(subtitles["unknown"] == "origin/main")
    #expect(subtitles["solo"] == "Local branch")
  }

  @Test
  func currentLocalRowOffersFastForwardPullPushAndUnsetUpstream() throws {
    let upstream = try remote("origin", "main", objectID: "b")
    let main = try local(
      "main", upstreamFullRefName: upstream.fullRefName, upstreamTrack: .behind(1))

    let row = try #require(source(branches: [main, upstream]).rows(context: context()).first)

    #expect(
      row.secondaryActions.map(\.title)
        == ["Fast-forward to origin/main", "Pull", "Push", "Unset Upstream", "Rename Branch"])
    #expect(
      row.secondaryActions.map { $0.actionID?.rawValue } == [
        "git.fast_forward_branch", "git.pull", "git.push", "git.unset_upstream",
        "git.open_rename_current_branch_modal",
      ])
    #expect(row.secondaryActions[0].payload == [
      "repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/main"),
    ])
  }

  @Test
  func fastForwardPullAndPushAppearOnlyWhileTheyCanRun() throws {
    let upstream = try remote("origin", "main", objectID: "b")
    let main = try local(
      "main", upstreamFullRefName: upstream.fullRefName, upstreamTrack: .behind(1))
    let source = GitBranchRootSearchSource(
      repositoryID: repositoryID, branches: [main, upstream],
      status: GitBranchSnapshot(currentName: "main"),
      availability: { request, _ in
        ["git.fast_forward_branch", "git.pull", "git.push"].contains(request.id.rawValue)
          ? .unavailable(GitBranchActionHandlers.mutationPending()) : .available
      })

    let row = try #require(source.rows(context: context()).first)

    #expect(row.secondaryActions.map(\.title) == ["Unset Upstream", "Rename Branch"])
  }

  @Test
  func otherLocalRowWithoutUpstreamOffersSetUpstreamPerRemoteThatHasTheBranch() throws {
    let main = try local("main")
    let topic = try local("topic")
    let origin = try remote("origin", "topic", objectID: "b")
    let fork = try remote("fork", "topic", objectID: "c")
    let elsewhere = try remote("origin", "other", objectID: "d")

    let rows = source(branches: [main, topic, origin, fork, elsewhere]).rows(context: context())
    let row = try #require(rows.first { $0.title == "topic" })

    #expect(
      row.secondaryActions.map(\.title)
        == ["Set Upstream to fork/topic", "Set Upstream to origin/topic", "Delete Branch"])
    #expect(row.secondaryActions[0].actionID == "git.set_upstream")
    #expect(row.secondaryActions[0].payload == [
      "repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/topic"),
      "upstream_full_ref_name": .string("refs/remotes/fork/topic"),
    ])
  }

  @Test
  func otherLocalRowWithAnUpstreamOffersUnsetAndNoFastForwardInAnotherWorktree() throws {
    let upstream = try remote("origin", "topic", objectID: "b")
    let free = try local(
      "free", upstreamFullRefName: upstream.fullRefName, upstreamTrack: .behind(2))
    let occupied = try local(
      "occupied", upstreamFullRefName: upstream.fullRefName, upstreamTrack: .behind(2),
      checkedOutWorktreePath: "/worktrees/occupied")

    let rows = source(branches: [try local("main"), free, occupied, upstream])
      .rows(context: context())

    #expect(
      try #require(rows.first { $0.title == "free" }).secondaryActions.map(\.title)
        == ["Fast-forward to origin/topic", "Unset Upstream", "Delete Branch"])
    #expect(
      try #require(rows.first { $0.title == "occupied" }).secondaryActions.map(\.title)
        == ["Unset Upstream"])
  }

  @Test
  func remoteTrackingRowOffersSetAsUpstreamOfCurrentAndDeleteOnRemote() throws {
    let tracked = try remote("origin", "main", objectID: "b")
    let other = try remote("origin", "dev", objectID: "c")
    let main = try local("main", upstreamFullRefName: tracked.fullRefName)

    let rows = source(branches: [main, tracked, other]).rows(context: context())
    let trackedRow = try #require(rows.first { $0.title == "origin/main" })
    let otherRow = try #require(rows.first { $0.title == "origin/dev" })

    // Already the current branch's upstream, so there is nothing to set.
    #expect(trackedRow.secondaryActions.map(\.title) == ["Checkout Branch As", "Delete on Remote"])
    #expect(
      otherRow.secondaryActions.map(\.title)
        == ["Checkout Branch As", "Set as Upstream of main", "Delete on Remote"])
    #expect(otherRow.secondaryActions[1].payload == [
      "repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/main"),
      "upstream_full_ref_name": .string("refs/remotes/origin/dev"),
    ])
    #expect(otherRow.secondaryActions[2].actionID == "git.delete_remote_branch")
    #expect(otherRow.secondaryActions[2].payload == [
      "repository_id": .string("/repo"), "full_ref_name": .string("refs/remotes/origin/dev"),
      "object_id": .string(String(repeating: "c", count: 40)),
    ])
  }

  @Test
  func detachedHeadHasNoCurrentBranchToSetAsUpstreamOf() throws {
    let other = try remote("origin", "dev", objectID: "c")
    let source = GitBranchRootSearchSource(
      repositoryID: repositoryID, branches: [try local("main"), other],
      status: GitBranchSnapshot(isDetached: true))

    let row = try #require(source.rows(context: context()).last)

    #expect(row.secondaryActions.map(\.title) == ["Checkout Branch As", "Delete on Remote"])
  }

  @Test
  func unavailableDispatcherAvailabilityKeepsRowsButRemovesDispatchTargets() throws {
    let topic = try local("topic")
    let source = GitBranchRootSearchSource(
      repositoryID: repositoryID,
      branches: [topic],
      status: GitBranchSnapshot(currentName: "main"),
      availability: { _, _ in
        .unavailable(GitBranchActionHandlers.mutationPending())
      }
    )

    let row = try #require(source.rows(context: context()).first)

    #expect(row.primaryAction.actionID == "git.switch_branch")
    #expect(row.primaryAction.enabled == false)
    #expect(row.primaryAction.unavailableReason == GitBranchActionHandlers.mutationPending().reason)
    #expect(row.secondaryActions.count == 1)
    #expect(row.secondaryActions.first?.actionID == "git.delete_branch")
    #expect(row.secondaryActions.first?.enabled == false)
    #expect(
      row.secondaryActions.first?.unavailableReason == GitBranchActionHandlers.mutationPending().reason)
  }

  @Test
  func absentSliceRepositoryMismatchOrMissingGenerationProducesNoRows() throws {
    let branch = try local("topic")

    #expect(
      GitBranchRootSearchSource(
        repositoryID: repositoryID,
        branches: nil,
        status: GitBranchSnapshot(currentName: "main")
      ).rows(context: context()).isEmpty
    )
    #expect(
      source(branches: [branch]).rows(
        context: context(repoRoot: "/other")
      ).isEmpty
    )
    #expect(
      source(branches: [branch]).rows(
        context: context(contextGeneration: nil)
      ).isEmpty
    )
  }

  private func source(
    branches: [GitBranchEntry],
    currentName: String = "main"
  ) -> GitBranchRootSearchSource {
    GitBranchRootSearchSource(
      repositoryID: repositoryID,
      branches: branches,
      status: GitBranchSnapshot(currentName: currentName)
    )
  }

  private func context(
    repoRoot: String = "/repo",
    contextGeneration: Int? = 7
  ) -> RootSearchContext {
    RootSearchContext(
      capturedActionContext: ActionContextSnapshot(
        repo: RepoActionContext(
          root: repoRoot,
          branch: "main",
          contextGeneration: contextGeneration
        )
      ),
      activeContexts: [.gitPanel],
      paletteOpen: true
    )
  }

  private func local(
    _ name: String,
    objectID: Character = "a",
    upstreamFullRefName: String? = nil,
    upstreamTrack: GitBranchUpstreamTrack? = nil,
    checkedOutWorktreePath: String? = nil
  ) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/heads/\(name)",
      displayName: name,
      kind: .local,
      objectID: try GitObjectID(String(repeating: objectID, count: 40)),
      upstreamFullRefName: upstreamFullRefName,
      upstreamDisplayName: upstreamFullRefName?.replacingOccurrences(
        of: "refs/remotes/",
        with: ""
      ),
      upstreamTrack: upstreamTrack,
      checkedOutWorktreePath: checkedOutWorktreePath
    )
  }

  private func remote(
    _ remoteName: String,
    _ localName: String,
    objectID: Character
  ) throws -> GitBranchEntry {
    GitBranchEntry(
      fullRefName: "refs/remotes/\(remoteName)/\(localName)",
      displayName: "\(remoteName)/\(localName)",
      kind: .remoteTracking,
      objectID: try GitObjectID(String(repeating: objectID, count: 40)),
      remoteName: remoteName
    )
  }

  private func ids(_ result: RootSearchResult) -> [String] {
    result.sections.flatMap(\.rows).map(\.id)
  }
}
