import Foundation
import IbudoCore
import Testing

@Suite("GitRepositoryWatchContractSwiftPMTests")
struct GitRepositoryWatchContractSwiftPMTests {
  @Test
  func layoutCanonicalizesLocalPathsAndDeduplicatesSourcesWithoutLosingRoles() throws {
    let layout = try GitRepositoryWatchLayout(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      worktreeRoot: "/tmp/project/.",
      worktreeGitDirectory: "/tmp/project/.git",
      commonGitDirectory: "/tmp/project/.git/.",
      indexPath: "/tmp/project/.git/index",
      headPath: "/tmp/project/.git/index",
      refsDirectory: "/tmp/project/.git/refs",
      packedRefsPath: "/tmp/project/.git/packed-refs",
      stashRefPath: "/tmp/project/.git/refs/stash"
    )

    #expect(layout.worktreeRoot == "/tmp/project")
    #expect(layout.worktreeGitDirectory == "/tmp/project/.git")
    #expect(layout.commonGitDirectory == "/tmp/project/.git")
    #expect(layout.indexPath == "/tmp/project/.git/index")
    #expect(layout.headPath == "/tmp/project/.git/index")
    #expect(layout.refsDirectory == "/tmp/project/.git/refs")
    #expect(layout.packedRefsPath == "/tmp/project/.git/packed-refs")
    #expect(layout.stashRefPath == "/tmp/project/.git/refs/stash")
    #expect(layout.watchSources.count == 5)
    #expect(
      layout.watchSources.first { $0.path == "/tmp/project/.git/index" }?.roles
        == [.index, .head]
    )
    #expect(
      layout.watchSources.first { $0.path == "/tmp/project/.git/refs/stash" }?.roles
        == [.stashRef]
    )
  }

  @Test(
    arguments: [
      "",
      " ",
      "relative/repo",
      "/tmp/a\u{0}b",
      "ssh://host/repo",
      "user@host:/repo",
      "file:///tmp/repo",
      "/../repo",
    ])
  func layoutRejectsPathsThatAreNotNormalizedAbsoluteLocalPaths(path: String) {
    #expect(throws: GitRepositoryWatchContractError.self) {
      try GitRepositoryWatchLayout(
        repositoryID: GitRepositoryID(root: "/tmp/project"),
        worktreeRoot: path,
        worktreeGitDirectory: "/tmp/project/.git",
        commonGitDirectory: "/tmp/project/.git",
        indexPath: "/tmp/project/.git/index",
        headPath: "/tmp/project/.git/HEAD",
        refsDirectory: "/tmp/project/.git/refs",
        packedRefsPath: "/tmp/project/.git/packed-refs",
        stashRefPath: "/tmp/project/.git/refs/stash"
      )
    }
  }

  @Test
  func layoutRejectsRepositoryIdentityMismatchButAllowsExternalAdministrativePaths() throws {
    #expect(throws: GitRepositoryWatchContractError.repositoryMismatch) {
      try makeLayout(
        repositoryID: GitRepositoryID(root: "/tmp/other"),
        worktreeRoot: "/tmp/project",
        gitDirectory: "/tmp/project/.git"
      )
    }

    let linkedWorktree = try makeLayout(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      worktreeRoot: "/tmp/project",
      gitDirectory: "/var/git/main/worktrees/project"
    )

    #expect(linkedWorktree.worktreeGitDirectory == "/var/git/main/worktrees/project")
  }

  @Test
  func layoutRejectsASymlinkAliasForTheCanonicalRepositoryIdentity() throws {
    let fixtureRoot = FileManager.default.temporaryDirectory.appending(
      path: "ibudo-git-watch-contract-\(UUID().uuidString)")
    let canonicalRoot = fixtureRoot.appending(path: "canonical")
    let aliasRoot = fixtureRoot.appending(path: "alias")
    try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: aliasRoot.path,
      withDestinationPath: canonicalRoot.path
    )
    defer { try? FileManager.default.removeItem(at: fixtureRoot) }

    #expect(throws: GitRepositoryWatchContractError.repositoryMismatch) {
      try makeLayout(
        repositoryID: GitRepositoryID(root: canonicalRoot.path),
        worktreeRoot: aliasRoot.path,
        gitDirectory: canonicalRoot.appending(path: ".git").path
      )
    }
  }

  @Test
  func watcherSignalsCoverDetailedAndLifecycleEvents() {
    let signals: Set<GitRepositoryWatchSignal> = [
      .worktreeContent(.created),
      .worktreeContent(.changed),
      .worktreeContent(.removed),
      .worktreeContent(.renamed),
      .indexReplacement,
      .headReplacement,
      .refsChanged,
      .packedRefsChanged,
      .stashRefChanged,
      .rootChanged,
      .droppedDetail,
      .unknown,
      .unclassifiable,
      .streamFinished,
      .failure("watch_failed"),
    ]

    #expect(signals.count == 15)
  }

  @Test
  func refreshTriggersDemandAndReceiptsKeepTypedIdentity() throws {
    let sidebar = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: "source",
      resolvedContextGeneration: 4,
      terminalProviderGeneration: 9,
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      repoRoot: "/tmp/project/."
    )
    let changes = GitChangesPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: GitRepositoryID(root: "/tmp/project"),
      paneAcquisitionGeneration: 7,
      capturedSource: .uncommitted
    )
    let acquisition = GitRepositoryRefreshAcquisitionIdentity(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      generation: 12
    )
    let demand = try GitRepositoryDemand(
      id: GitRepositoryDemandID("demand"),
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      source: .changesPane(changes)
    )

    #expect(
      Set(GitRepositoryRefreshTrigger.allCases) == [.context, .discovery, .watcher, .manual, .mutation])
    #expect(sidebar.repoRoot == "/tmp/project")
    #expect(sidebar.workspaceID == WorkspaceID("workspace"))
    #expect(sidebar.terminalProviderGeneration == 9)
    #expect(changes.capturedRepositoryID == acquisition.repositoryID)
    #expect(changes.capturedSourceIdentity == .uncommitted)
    #expect(demand.source == .changesPane(changes))
    #expect(acquisition.generation == 12)
  }

  @Test
  func demandRejectsARepositoryThatDoesNotMatchItsConsumerReceipt() {
    let changes = GitChangesPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: GitRepositoryID(root: "/tmp/project"),
      paneAcquisitionGeneration: 1,
      capturedSource: .uncommitted
    )

    #expect(throws: GitRepositoryWatchContractError.repositoryMismatch) {
      try GitRepositoryDemand(
        id: GitRepositoryDemandID("demand"),
        repositoryID: GitRepositoryID(root: "/tmp/other"),
        source: .changesPane(changes)
      )
    }
  }

  private func makeLayout(
    repositoryID: GitRepositoryID,
    worktreeRoot: String,
    gitDirectory: String
  ) throws -> GitRepositoryWatchLayout {
    try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: worktreeRoot,
      worktreeGitDirectory: gitDirectory,
      commonGitDirectory: gitDirectory,
      indexPath: "\(gitDirectory)/index",
      headPath: "\(gitDirectory)/HEAD",
      refsDirectory: "\(gitDirectory)/refs",
      packedRefsPath: "\(gitDirectory)/packed-refs",
      stashRefPath: "\(gitDirectory)/refs/stash"
    )
  }
}
