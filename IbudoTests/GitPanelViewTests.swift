import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelViewTests: XCTestCase {
  func testResolvedRepoExposesCompactGitSidebarContent() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            branch: GitBranchSnapshot(
              currentName: "main",
              upstreamName: "origin/main",
              aheadCount: 2,
              behindCount: 1
            ),
            changedFiles: [
              GitChangedFile(
                path: "Sources/App.swift",
                stagedState: .modified,
                bucket: .staged,
                additions: 4,
                deletions: 1
              ),
              GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged),
              GitChangedFile(
                path: "Notes.txt",
                status: .untracked,
                unstagedState: .untracked,
                bucket: .untracked
              ),
              GitChangedFile(
                path: "Conflict.swift",
                status: .conflicted,
                stagedState: .conflicted,
                unstagedState: .conflicted,
                bucket: .conflicted
              ),
              GitChangedFile(
                path: "NewName.swift",
                oldPath: "OldName.swift",
                status: .renamed,
                stagedState: .renamed,
                bucket: .renamed
              ),
              GitChangedFile(
                path: "Deleted.swift",
                status: .deleted,
                unstagedState: .deleted,
                bucket: .deleted
              ),
              GitChangedFile(
                path: "Package.swift",
                stagedState: .modified,
                unstagedState: .modified,
                bucket: .partiallyStaged
              ),
            ],
            recentHistory: [
              GitHistoryEntry(
                hash: "abc123def456",
                shortHash: "abc123d",
                authorName: "A",
                subject: "Tighten Git context"
              ),
              GitHistoryEntry(
                hash: "def456abc123",
                shortHash: "def456a",
                authorName: "B",
                subject: "Add sidebar"
              ),
            ],
            stashes: [
              GitStashEntry(ref: "stash@{0}", index: 0, subject: "WIP panel", branchName: "main")
            ]
          )
        )
      ),
      transient: GitPanelTransientState(commitDraft: "  Commit sidebar  ")
    )

    XCTAssertEqual(model.title, "ibudo")
    XCTAssertTrue(model.visibleText.contains("Trusted root"))
    XCTAssertTrue(model.visibleText.contains("~/Documents/ibudo"))
    XCTAssertTrue(model.visibleText.contains("main"))
    XCTAssertTrue(model.visibleText.contains("origin/main"))
    XCTAssertTrue(model.visibleText.contains("2 ahead, 1 behind"))
    XCTAssertTrue(model.visibleText.contains("Refresh"))
    XCTAssertTrue(model.visibleText.contains("Ready"))
    XCTAssertEqual(
      model.sections.map(\.title),
      ["Staged", "Unstaged", "Untracked", "Conflicted", "Renamed", "Deleted", "Partially Staged"]
    )
    XCTAssertTrue(model.visibleText.contains("Sources/App.swift"))
    XCTAssertTrue(model.visibleText.contains("+4 -1"))
    XCTAssertTrue(model.visibleText.contains("OldName.swift -> NewName.swift"))
    XCTAssertTrue(model.visibleText.contains("Commit sidebar"))
    XCTAssertTrue(model.isCommitEnabled)
    XCTAssertTrue(model.visibleText.contains("Tighten Git context"))
    XCTAssertTrue(model.visibleText.contains("abc123d"))
    XCTAssertTrue(model.visibleText.contains("1 stash"))
    XCTAssertTrue(model.visibleText.contains("WIP panel"))
    XCTAssertTrue(model.visibleText.contains("Create PR"))
    XCTAssertTrue(model.visibleText.contains("Unavailable"))

    XCTAssertEqual(
      model.visibleActionIDs,
      ["git.open_changes", "git.refresh", "git.unstage_file", "git.stage_file", "git.commit"]
    )
    XCTAssertEqual(
      model.request(for: "git.commit"),
      ActionRequest(id: "git.commit", payload: ["message": .string("Commit sidebar")])
    )
    XCTAssertNil(model.request(for: "github.open_pr"))
  }

  func testRowActionsAreOnlyExposedWhereValidAndPendingRowsAreDisabled() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "staged.swift",
                stagedState: .modified,
                unstagedState: .none,
                bucket: .staged
              ),
              GitChangedFile(path: "unstaged.swift", unstagedState: .modified, bucket: .unstaged),
              GitChangedFile(
                path: "staged-delete.swift",
                stagedState: .deleted,
                unstagedState: .none,
                bucket: .deleted
              ),
              GitChangedFile(
                path: "renamed-new.swift",
                oldPath: "renamed-old.swift",
                status: .renamed,
                unstagedState: .renamed,
                bucket: .renamed
              ),
              GitChangedFile(
                path: "both.swift",
                stagedState: .modified,
                unstagedState: .modified,
                bucket: .partiallyStaged
              ),
            ]
          )
        )
      ),
      transient: GitPanelTransientState(pendingRowOperations: ["unstaged.swift": .stage])
    )

    XCTAssertEqual(model.row(path: "staged.swift")?.actionIDs, ["git.unstage_file"])
    XCTAssertEqual(model.row(path: "staged-delete.swift")?.actionIDs, ["git.unstage_file"])
    XCTAssertEqual(model.row(path: "renamed-new.swift")?.actionIDs, ["git.stage_file"])
    XCTAssertEqual(
      model.row(path: "both.swift")?.actionIDs, ["git.unstage_file", "git.stage_file"])
    XCTAssertEqual(model.row(path: "unstaged.swift")?.actionIDs, [])
    XCTAssertEqual(model.row(path: "unstaged.swift")?.pendingTitle, "Staging")
    XCTAssertNil(model.request(forRowPath: "unstaged.swift", actionID: "git.stage_file"))
    XCTAssertNil(model.request(forRowPath: "staged-delete.swift", actionID: "git.stage_file"))
    XCTAssertEqual(
      model.request(forRowPath: "renamed-new.swift", actionID: "git.stage_file"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("renamed-new.swift")])
    )
    XCTAssertEqual(
      model.request(forRowPath: "renamed-new.swift", actionID: "git.open_changes"),
      ActionRequest(id: "git.open_changes", payload: ["path": .string("renamed-new.swift")])
    )
    XCTAssertEqual(
      model.request(forRowPath: "both.swift", actionID: "git.stage_file"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("both.swift")])
    )
    XCTAssertNil(model.request(forRowPath: "missing.swift", actionID: "git.open_changes"))
  }

  func testConflictedBucketRowsExposeStageWithoutDestructiveActions() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "bucket-conflict.swift",
                status: .conflicted,
                stagedState: .conflicted,
                unstagedState: .conflicted,
                bucket: .conflicted,
                conflict: GitFileConflict(kind: .bothModified)
              ),
              GitChangedFile(
                path: "resolved-conflict.swift",
                status: .modified,
                stagedState: .none,
                unstagedState: .modified,
                bucket: .conflicted
              ),
            ]
          )
        )
      )
    )

    for path in ["bucket-conflict.swift", "resolved-conflict.swift"] {
      XCTAssertEqual(model.row(path: path)?.actionIDs, ["git.stage_file"], "path: \(path)")
      XCTAssertTrue(model.row(path: path)?.canStage ?? false, "path: \(path)")
      XCTAssertFalse(model.row(path: path)?.canUnstage ?? true, "path: \(path)")
      XCTAssertEqual(
        model.request(forRowPath: path, actionID: "git.stage_file"),
        ActionRequest(id: "git.stage_file", payload: ["path": .string(path)]),
        "path: \(path)"
      )
      XCTAssertNil(model.request(forRowPath: path, actionID: "git.unstage_file"), "path: \(path)")
    }
  }

  func testCommitRequiresStagedChangesAndTrimmedDraft() throws {
    let stagedBlank = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(path: "a", stagedState: .modified, bucket: .staged)
            ]
          )
        )
      ),
      transient: GitPanelTransientState(commitDraft: " \n ")
    )
    XCTAssertFalse(stagedBlank.isCommitEnabled)
    XCTAssertNil(stagedBlank.request(for: "git.commit"))

    let unstagedMessage = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(path: "a", unstagedState: .modified, bucket: .unstaged)
            ]
          )
        )
      ),
      transient: GitPanelTransientState(commitDraft: "Message")
    )
    XCTAssertFalse(unstagedMessage.isCommitEnabled)
    XCTAssertNil(unstagedMessage.request(for: "git.commit"))
  }

  func testCommitIsDisabledWhileRowOperationIsPending() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(path: "staged.swift", stagedState: .modified, bucket: .staged),
              GitChangedFile(path: "unstaged.swift", unstagedState: .modified, bucket: .unstaged),
            ]
          )
        )
      ),
      transient: GitPanelTransientState(
        commitDraft: "Commit staged changes",
        pendingRowOperations: ["unstaged.swift": .stage]
      )
    )

    XCTAssertFalse(model.isCommitEnabled)
    XCTAssertNil(model.request(for: "git.commit"))
    XCTAssertFalse(model.visibleActionIDs.contains("git.commit"))
  }

  func testCleanRepoShowsOneCleanStateWithoutEmptyBuckets() throws {
    let model = GitPanelModel(state: .resolved(context(snapshot: snapshot(changedFiles: []))))

    XCTAssertEqual(model.cleanStateTitle, "Working tree clean")
    XCTAssertEqual(model.sections, [])
    XCTAssertEqual(model.visibleText.filter { $0 == "No changes" }.count, 1)
    XCTAssertFalse(model.visibleText.contains("Staged"))
    XCTAssertFalse(model.visibleText.contains("Unstaged"))
  }

  func testResolvedRepoWithoutSnapshotDoesNotReportCleanOrShowCommitControls() throws {
    let model = GitPanelModel(state: .resolved(contextWithoutSnapshot()))

    XCTAssertEqual(model.statusTitle, "Repository ready")
    XCTAssertEqual(model.refreshStateTitle, "Loading")
    XCTAssertNil(model.cleanStateTitle)
    XCTAssertNil(model.cleanStateDetail)
    XCTAssertFalse(model.isCommitEnabled)
    XCTAssertFalse(model.showsCommitControls)
    XCTAssertFalse(model.visibleText.contains("Working tree clean"))
    XCTAssertFalse(model.visibleText.contains("No changes"))
  }

  func testInlineFailureAndUnavailablePRAreVisibleButNonRunnable() throws {
    let model = GitPanelModel(
      state: .resolved(context(snapshot: snapshot())),
      transient: GitPanelTransientState(
        inlineFailure: GitPanelInlineFailure(
          actionID: "git.stage_file",
          message: "Stage failed. Retry after refreshing Git status.",
          recovery: "Refresh Git status and retry."
        )
      )
    )

    XCTAssertTrue(model.visibleText.contains("Stage failed. Retry after refreshing Git status."))
    XCTAssertTrue(model.visibleText.contains("Refresh Git status and retry."))
    XCTAssertTrue(model.visibleText.contains("Create PR"))
    XCTAssertNil(model.request(for: "github.open_pr"))
  }

  func testAllowedStatesExposeExpectedBaseContent() throws {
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
    XCTAssertEqual(resolved.request(for: "git.open_changes"), ActionRequest(id: "git.open_changes"))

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
      XCTAssertNil(model.request(for: "git.open_changes"))
      XCTAssertFalse(model.showsCommitControls)
    }
  }

  func testResolvingStateDoesNotRenderCommitControls() throws {
    let model = GitPanelModel(
      state: .resolving(target: target(localCWD: "/Users/asyl/Documents/ibudo/Sources"))
    )

    XCTAssertFalse(model.showsCommitControls)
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
    XCTAssertEqual(model.request(for: "git.open_changes"), ActionRequest(id: "git.open_changes"))
    XCTAssertTrue(model.visibleActionIDs.contains("git.refresh"))
  }

  func testForbiddenRunnableGitActionsAreAbsent() throws {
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
      "Discard", "Amend", "Pull", "Push", "GitHub", "diff", "checkout", "reset",
    ]
    let forbiddenActions: [ActionID] = [
      "git.stage", "git.unstage", "git.discard_selected", "git.amend", "git.stash",
      "git.pull", "git.push", "github.open_pr", "git.checkout", "git.reset",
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

  func testGitPanelViewExposesOpenChangesActionForDispatch() throws {
    var dispatchedRequests: [ActionRequest] = []
    let model = GitPanelModel(state: .resolved(context(snapshotBranch: "main")))
    let view = GitPanelView(
      model: model,
      dispatch: { request in
        dispatchedRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    XCTAssertNotNil(view)
    XCTAssertEqual(model.primaryActionTitle, "Open Changes")
    XCTAssertTrue(model.visibleActionIDs.contains("git.open_changes"))

    if let request = model.openChangesRequest() {
      _ = view.dispatch(request)
    }

    XCTAssertEqual(dispatchedRequests, [ActionRequest(id: "git.open_changes")])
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
    context(snapshot: snapshot(branch: GitBranchSnapshot(currentName: snapshotBranch)))
  }

  private func context(snapshot: GitRepositorySnapshot) -> GitFocusedRepoContext {
    context(snapshot: Optional(snapshot))
  }

  private func contextWithoutSnapshot() -> GitFocusedRepoContext {
    context(snapshot: nil)
  }

  private func context(snapshot: GitRepositorySnapshot?) -> GitFocusedRepoContext {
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
      snapshot: snapshot,
      resolvedAt: Date(timeIntervalSince1970: 1),
      requestID: GitRequestID("request-1"),
      contextGeneration: 1
    )
  }

  private func snapshot(
    branch: GitBranchSnapshot = GitBranchSnapshot(currentName: "main"),
    changedFiles: [GitChangedFile] = [],
    recentHistory: [GitHistoryEntry] = [],
    stashes: [GitStashEntry] = []
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/Users/asyl/Documents/ibudo"),
      displayName: "ibudo",
      branch: branch,
      workingTree: GitWorkingTreeSnapshot(
        statusBuckets: Array(Set(changedFiles.map(\.bucket))),
        changedFiles: changedFiles
      ),
      recentHistory: recentHistory,
      stashes: stashes,
      availability: GitRepositoryAvailability(state: .available)
    )
  }

}
