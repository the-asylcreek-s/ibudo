import Foundation
import IbudoCore
import Testing

@Suite("GitRepositoryWatchContractSwiftPMTests")
struct GitRepositoryWatchContractSwiftPMTests {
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
    let changes = GitDiffPaneRefreshReceipt(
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
      source: .diffPane(changes)
    )

    #expect(
      Set(GitRepositoryRefreshTrigger.allCases) == [.context, .discovery, .watcher, .manual, .mutation])
    #expect(sidebar.repoRoot == "/tmp/project")
    #expect(sidebar.workspaceID == WorkspaceID("workspace"))
    #expect(sidebar.terminalProviderGeneration == 9)
    #expect(changes.capturedRepositoryID == acquisition.repositoryID)
    #expect(changes.capturedSourceIdentity == .uncommitted)
    #expect(demand.source == .diffPane(changes))
    #expect(acquisition.generation == 12)
  }

  @Test
  func demandRejectsARepositoryThatDoesNotMatchItsConsumerReceipt() {
    let changes = GitDiffPaneRefreshReceipt(
      paneContentID: "changes",
      capturedRepositoryID: GitRepositoryID(root: "/tmp/project"),
      paneAcquisitionGeneration: 1,
      capturedSource: .uncommitted
    )

    #expect(throws: GitRepositoryWatchContractError.repositoryMismatch) {
      try GitRepositoryDemand(
        id: GitRepositoryDemandID("demand"),
        repositoryID: GitRepositoryID(root: "/tmp/other"),
        source: .diffPane(changes)
      )
    }
  }
}
