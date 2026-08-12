import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelRemotePickerStateTests: XCTestCase {
  func testSessionCapturesContextAndInvalidatesOnRepositoryRetarget() {
    let identityA = identity(root: "/repo-a", generation: 1)
    let identityB = identity(root: "/repo-b", generation: 2)
    let contextA = actionContext(root: "/repo-a", generation: 1)
    var picker = GitPanelRemotePickerState()
    XCTAssertTrue(picker.present(.fetch, identity: identityA, context: contextA))
    XCTAssertEqual(picker.session?.context, contextA)
    XCTAssertEqual(picker.session?.action, .fetch)
    XCTAssertTrue(picker.isPresented(.fetch, matching: identityA))
    XCTAssertNotNil(picker.session(for: .fetch, matching: identityA))

    picker.rebind(to: identityB)
    XCTAssertNil(picker.session)
    XCTAssertFalse(picker.isPresented(.fetch, matching: identityB))
    XCTAssertNil(picker.session(for: .fetch, matching: identityB))
  }

  func testSessionRejectsContextThatDoesNotMatchPanelIdentity() {
    let identity = identity(root: "/repo-a", generation: 1)
    var picker = GitPanelRemotePickerState()

    XCTAssertFalse(
      picker.present(
        .publish, identity: identity,
        context: actionContext(root: "/repo-b", generation: 1)))
    XCTAssertNil(picker.session)

    XCTAssertTrue(
      picker.present(
        .publish, identity: identity,
        context: actionContext(root: "/repo-a", generation: 1)))
    picker.cancel()
    XCTAssertNil(picker.session)
  }

  private func identity(root: String, generation: Int) -> GitPanelRemotePickerIdentity {
    GitPanelRemotePickerIdentity(
      repositoryID: GitRepositoryID(root: root),
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: "pane",
      contextGeneration: generation)
  }

  private func actionContext(root: String, generation: Int) -> ActionContextSnapshot {
    ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
      lastTerminalLikePane: TerminalLikeActionContext(
        id: "pane", sourcePaneTitle: "Terminal", sourcePaneIndex: 0,
        localCWD: root),
      repo: RepoActionContext(root: root, contextGeneration: generation))
  }
}
