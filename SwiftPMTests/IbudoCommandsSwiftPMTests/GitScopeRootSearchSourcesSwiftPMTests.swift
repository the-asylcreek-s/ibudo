import IbudoCommands
import IbudoCore
import Testing

struct GitScopeRootSearchSourcesSwiftPMTests {
  private let repositoryID = GitRepositoryID(root: "/repo")
  private let context = RootSearchContext(
    capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel], paletteOpen: true)

  @Test
  func stashRowsOpenTheDiffAndOfferApplyPopAndDrop() throws {
    let entry = GitStashEntry(
      ref: "stash@{1}", index: 1, objectID: try GitObjectID(String(repeating: "a", count: 40)),
      subject: "WIP on login", branchName: "main")
    let rows = GitStashRootSearchSource(
      repositoryID: repositoryID, targets: [GitStashSearchTarget(id: "stash-target", entry: entry)]
    ).rows(context: context)

    let row = try #require(rows.first)
    #expect(row.kind == .gitStash)
    #expect(row.title == "WIP on login")
    #expect(row.primaryAction.actionID == "git.open_stash_diff")
    #expect(row.secondaryActions.map(\.actionID) == ["git.apply_stash", "git.pop_stash", "git.drop_stash"])
    #expect(([row.primaryAction] + row.secondaryActions).allSatisfy { $0.payload == ["target_id": .string("stash-target")] })
  }

  @Test
  func historyRowsOpenTheCommitDiff() throws {
    let entry = GitHistoryEntry(
      objectID: try GitObjectID(String(repeating: "b", count: 40)), shortHash: "bbbbbbb",
      authorName: "Ada", subject: "Fix login")
    let rows = GitHistoryRootSearchSource(
      repositoryID: repositoryID,
      targets: [GitHistorySearchTarget(id: "commit-target", entry: entry)]
    ).rows(context: context)

    let row = try #require(rows.first)
    #expect(row.kind == .gitCommit)
    #expect(row.subtitle == "bbbbbbb · Ada")
    #expect(row.primaryAction.actionID == "git.open_commit_diff")
    #expect(row.primaryAction.payload == ["target_id": .string("commit-target")])
    #expect(row.secondaryActions.isEmpty)
  }

  @Test
  func remoteRowsFetchFromThatRemoteAndFollowActionAvailability() throws {
    let origin = try GitRemoteName("origin")
    let backup = try GitRemoteName("backup")
    let rows = GitRemoteRootSearchSource(
      repositoryID: repositoryID, remotes: [origin, backup], upstreamRemote: origin,
      availability: { request, _ in
        request.id == "git.publish"
          ? .unavailable(ActionUnavailable(reason: "Upstream is set.", diagnosticCode: "x"))
          : .available
      }
    ).rows(context: context)

    #expect(rows.map(\.title) == ["origin", "backup"])
    #expect(rows.map(\.subtitle) == ["Upstream remote", "Remote"])
    let backupRow = try #require(rows.last)
    #expect(backupRow.primaryAction.actionID == "git.fetch")
    #expect(backupRow.primaryAction.payload == ["remote": .string("backup")])
    #expect(backupRow.primaryAction.enabled)
    #expect(backupRow.secondaryActions.map(\.actionID) == ["git.publish"])
    #expect(backupRow.secondaryActions.map(\.enabled) == [false])
  }
}
