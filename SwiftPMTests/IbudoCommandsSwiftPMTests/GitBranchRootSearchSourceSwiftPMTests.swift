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
    #expect(currentRow.secondaryActions.map(\.title) == ["Rename Branch"])
    #expect(
      currentRow.secondaryActions.first?.payload == [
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
    #expect(remoteRow.secondaryActions.map(\.title) == ["Checkout Branch As"])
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
    #expect(occupiedRow.primaryAction.actionID == nil)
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

    #expect(summary["main"] == "Current Branch | Current branch")
    #expect(summary["origin/main"] == "On main | Remote branch · current upstream")
    #expect(summary["occupied"] == "In Another Worktree | Checked out in occupied")
    #expect(summary["origin/linked"] == "In Another Worktree | Checked out in linked")
    #expect(summary["origin/conflict"] == "Name Taken: Use ⌘K | Remote branch · local name taken")
    #expect(summary["topic"] == "Switch Branch | Local branch")
    for title in ["main", "origin/main", "occupied", "origin/linked", "origin/conflict"] {
      let action = try #require(rows.first { $0.title == title }).primaryAction
      #expect(!action.enabled && action.actionID == nil)
    }
    let reasons = Dictionary(
      uniqueKeysWithValues: rows.map { ($0.title, $0.primaryAction.unavailableReason) })
    #expect(reasons["main"] == "This is the current branch.")
    #expect(reasons["occupied"] == "Checked out in another worktree: occupied.")
    #expect(reasons["origin/main"] == "The local branch main is already checked out.")
    #expect(reasons["topic"] == .some(nil))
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
