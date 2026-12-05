import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

struct FocusedPaneFolderSwiftPMTests {
  private func preview(_ location: FilePreviewLocation, index: Int = 3) -> PaneContentRecord {
    PaneContentRecord(
      id: "preview", displayIndex: index, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(location: location), fallbackTitle: "Preview")
  }

  private func diff(endpoint: GitRepositoryEndpoint) -> PaneContentRecord {
    PaneContentRecord(
      id: "diff", displayIndex: 4, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: "/repo", repositoryID: GitRepositoryID(root: "/repo", endpoint: endpoint),
        sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "source"),
      fallbackTitle: "Diff")
  }

  @Test func terminalsReportTheirKindSoTheirWorkingDirectoryStaysTheirOwn() {
    #expect(
      FocusedPaneFolder.resolve(PaneContentRecord(id: "t", displayIndex: 1, kind: .terminal, fallbackTitle: "t"))
        == .terminal)
    #expect(
      FocusedPaneFolder.resolve(PaneContentRecord(id: "s", displayIndex: 2, kind: .sshTerminal, fallbackTitle: "s"))
        == .sshTerminal)
  }

  @Test func ownerPreviewUsesItsOwnRootAndNamesItself() throws {
    let location = try LocalFileLocation(path: "/repo/docs/app.txt", rootPath: "/repo")
    #expect(
      FocusedPaneFolder.resolve(preview(.local(location)))
        == .local(path: "/repo", title: "app.txt", index: 3))
  }

  @Test func ownerPreviewWithoutARootUsesItsFolder() throws {
    let location = try LocalFileLocation(path: "/repo/docs/app.txt")
    #expect(
      FocusedPaneFolder.resolve(preview(.local(location)))
        == .local(path: "/repo/docs", title: "app.txt", index: 3))
  }

  @Test func remotePreviewKeepsItsHost() throws {
    let location = try RemoteFileLocation(
      sourcePaneContentID: "ssh", launchIdentity: .testProfile(address: "book"),
      rootPath: "/srv", path: "/srv/a.txt")
    #expect(FocusedPaneFolder.resolve(preview(.remote(location))) == .remotePreview(location))
  }

  @Test func localDiffUsesItsRepositoryRoot() {
    #expect(
      FocusedPaneFolder.resolve(diff(endpoint: .local))
        == .local(path: "/repo", title: "repo", index: 4))
  }

  @Test func sshDiffNamesItsRepositoryRootThroughItsSourcePane() throws {
    let launch = SSHPaneLaunchIdentity.testProfile()
    let location = try RemoteFileLocation(
      sourcePaneContentID: "source", launchIdentity: launch, rootPath: "/repo", path: "/repo")
    #expect(FocusedPaneFolder.resolve(diff(endpoint: .ssh(launch))) == .remoteDiff(location))
  }

  @Test func panesWithoutAFolderAreEmpty() {
    for kind in [PaneKind.browser, .capturedPanel] {
      #expect(
        FocusedPaneFolder.resolve(PaneContentRecord(id: "x", displayIndex: 1, kind: kind, fallbackTitle: "x"))
          == FocusedPaneFolder.none)
    }
    #expect(FocusedPaneFolder.resolve(nil) == FocusedPaneFolder.none)
  }

  @Test func longTitlesAreBounded() throws {
    let name = String(repeating: "a", count: 200) + ".txt"
    let location = try LocalFileLocation(path: "/repo/" + name, rootPath: "/repo")
    guard case .local(_, let title, _) = FocusedPaneFolder.resolve(preview(.local(location))) else {
      Issue.record("Expected a local folder")
      return
    }
    #expect(title.count == 80)
  }
}
