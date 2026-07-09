import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelViewTests: XCTestCase {
  func testAllowedStatesExposeExpectedNarrowContent() throws {
    let resolving = GitPanelModel(
      state: .resolving(target: target(localCWD: "/Users/asyl/Documents/ibudo/Sources"))
    )
    XCTAssertEqual(resolving.title, "Git")
    XCTAssertEqual(resolving.statusTitle, "Resolving repository")
    XCTAssertEqual(resolving.statusDetail, "Terminal 2")
    XCTAssertNil(resolving.primaryActionTitle)

    let resolved = GitPanelModel(state: .resolved(context(snapshotBranch: "main")))
    XCTAssertEqual(resolved.title, "ibudo")
    XCTAssertEqual(resolved.statusTitle, "Repository ready")
    XCTAssertEqual(
      resolved.rows,
      [
        GitPanelRow(label: "Root", value: "~/Documents/ibudo"),
        GitPanelRow(label: "Branch", value: "main"),
        GitPanelRow(label: "Source", value: "Terminal 2"),
      ])
    XCTAssertEqual(resolved.primaryActionTitle, "Open Changes")
    XCTAssertEqual(resolved.openChangesRequest(), ActionRequest(id: "git.open_changes"))

    let noBranch = GitPanelModel(state: .resolved(context(snapshotBranch: nil)))
    XCTAssertEqual(noBranch.rows.map(\.label), ["Root", "Source"])
  }

  func testUnavailableStatesExposeExpectedMessagesWithoutActions() {
    let cases: [(GitFocusedRepoUnavailableReason, String, String?)] = [
      (.notARepository, "No repository", "Current local folder is not in a Git repository."),
      (.noLocalCWD, "Local folder unavailable", "The focused local terminal has no folder yet."),
      (
        .remoteGitUnavailable, "Remote Git unavailable",
        "SSH and remote terminal Git are not available yet."
      ),
      (.noTerminalContext, "No terminal context", "Focus a terminal pane to resolve Git context."),
      (.pathMissing, "Local folder missing", "The focused terminal folder is not available."),
      (
        .pathNotAbsolute, "Local folder unavailable", "The focused terminal folder is not absolute."
      ),
      (.gitUnavailable, "Git unavailable", "Local Git is not available for the focused folder."),
      (
        .repoUnavailable, "Repository unavailable",
        "Git context is not available for the focused folder."
      ),
      (
        .staleResult, "Repository unavailable",
        "Git context is not available for the focused folder."
      ),
      (
        .refreshFailed, "Repository metadata unavailable",
        "Git context is not available for the focused folder."
      ),
    ]

    for (reason, title, detail) in cases {
      let model = GitPanelModel(
        state: .unavailable(GitFocusedRepoUnavailableState(reason: reason))
      )

      XCTAssertEqual(model.statusTitle, title)
      XCTAssertEqual(model.statusDetail, detail, "reason: \(reason.rawValue)")
      XCTAssertNil(model.primaryActionTitle)
      XCTAssertNil(model.openChangesRequest())
    }
  }

  func testSnapshotMetadataFailureKeepsResolvedContextWithOpenChangesAffordance() throws {
    let model = GitPanelModel(
      state: .refreshFailed(context: context(snapshotBranch: "main"), reason: .refreshFailed)
    )

    XCTAssertEqual(model.title, "ibudo")
    XCTAssertEqual(model.statusTitle, "Repository metadata unavailable")
    XCTAssertEqual(model.statusDetail, "Using the last resolved repository context.")
    XCTAssertEqual(
      model.rows,
      [
        GitPanelRow(label: "Root", value: "~/Documents/ibudo"),
        GitPanelRow(label: "Branch", value: "main"),
        GitPanelRow(label: "Source", value: "Terminal 2"),
      ])
    XCTAssertEqual(model.primaryActionTitle, "Open Changes")
    XCTAssertEqual(model.openChangesRequest(), ActionRequest(id: "git.open_changes"))
    XCTAssertFalse(model.visibleActionIDs.contains("git.refresh"))
  }

  func testForbiddenRichGitSurfaceLabelsAndActionsAreAbsent() throws {
    let models = [
      GitPanelModel(state: .resolved(context(snapshotBranch: "main"))),
      GitPanelModel(
        state: .refreshFailed(context: context(snapshotBranch: "main"), reason: .refreshFailed)
      ),
      GitPanelModel(
        state: .unavailable(GitFocusedRepoUnavailableState(reason: .notARepository))
      ),
    ]
    let forbiddenLabels = [
      "Refresh", "Stage", "Unstage", "Discard", "Commit", "Amend", "Stash", "Pull", "Push",
      "PR", "GitHub", "History", "bucket", "diff",
    ]
    let forbiddenActions: [ActionID] = [
      "git.refresh", "git.stage", "git.unstage", "git.discard_selected", "git.commit",
      "git.amend", "git.stash", "git.pull", "git.push", "github.open_pr",
    ]

    for model in models {
      let text = model.visibleText.joined(separator: " ")
      for label in forbiddenLabels {
        XCTAssertFalse(text.contains(label), "Unexpected label \(label) in \(text)")
      }
      for actionID in forbiddenActions {
        XCTAssertFalse(model.visibleActionIDs.contains(actionID), "Unexpected action \(actionID)")
      }
    }
  }

  func testGitPanelViewCanBeConstructedWithModelAndDispatcher() throws {
    let view = GitPanelView(
      model: GitPanelModel(state: .resolved(context(snapshotBranch: "main"))),
      dispatch: { request in
        XCTAssertEqual(request, ActionRequest(id: "git.open_changes"))
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    XCTAssertNotNil(view)
  }

  private func target(localCWD: String) -> GitFocusedRepoTarget {
    GitFocusedRepoTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 2,
      localCWD: localCWD,
      cwdSource: .shellReported,
      terminalProviderGeneration: 4
    )
  }

  private func context(snapshotBranch: String?) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 2,
      localCWD: "/Users/asyl/Documents/ibudo/Sources",
      cwdSource: .shellReported,
      terminalProviderGeneration: 4,
      repositoryID: GitRepositoryID(root: "/Users/asyl/Documents/ibudo"),
      repoRoot: "/Users/asyl/Documents/ibudo",
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: "/Users/asyl/Documents/ibudo"),
        displayName: "ibudo",
        branch: GitBranchSnapshot(currentName: snapshotBranch),
        availability: GitRepositoryAvailability(state: .available)
      ),
      resolvedAt: Date(timeIntervalSince1970: 1),
      requestID: GitRequestID("request-1"),
      contextGeneration: 1
    )
  }
}
