import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

// The panel abbreviates paths under the current home, so the fixture repo must live there.
private let fixtureRepoRoot = FileManager.default.homeDirectoryForCurrentUser
  .appendingPathComponent("Documents/ibudo").path

@MainActor
final class GitPanelViewTests: XCTestCase {
  func testWorkingTreeUsesStableTrackedUntrackedAndConflictBuckets() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "staged.swift",
                stagedState: .modified,
                bucket: .staged
              ),
              GitChangedFile(
                path: "unstaged.swift",
                unstagedState: .modified,
                bucket: .unstaged
              ),
              GitChangedFile(
                path: "partial.swift",
                stagedState: .modified,
                unstagedState: .modified,
                bucket: .partiallyStaged
              ),
              GitChangedFile(
                path: "new.swift",
                status: .untracked,
                unstagedState: .untracked,
                bucket: .untracked
              ),
              GitChangedFile(
                path: "conflict.swift",
                status: .conflicted,
                stagedState: .conflicted,
                unstagedState: .conflicted,
                bucket: .conflicted,
                conflict: GitFileConflict(kind: .bothModified)
              ),
              GitChangedFile(
                path: "resolved.swift",
                status: .modified,
                unstagedState: .modified,
                bucket: .conflicted
              ),
            ]
          )
        )
      )
    )

    XCTAssertEqual(model.sections.map(\.title), ["Tracked", "Untracked", "Conflicts"])
    XCTAssertEqual(
      model.sections.first { $0.title == "Tracked" }?.rows.map(\.path),
      ["partial.swift", "resolved.swift", "staged.swift", "unstaged.swift"]
    )
    XCTAssertEqual(
      model.sections.first { $0.title == "Untracked" }?.rows.map(\.path),
      ["new.swift"]
    )
    XCTAssertEqual(
      model.sections.first { $0.title == "Conflicts" }?.rows.map(\.path),
      ["conflict.swift"]
    )
    XCTAssertEqual(
      model.row(path: "partial.swift")?.actionIDs, ["git.unstage_file", "git.stage_file"])
    XCTAssertEqual(model.row(path: "conflict.swift")?.actionIDs, [])
  }

  func testRepositoriesFoundThroughASymlinkedFolderCanBeChosen() {
    // Git reports repositories by their real paths, so none starts with the folder's own path.
    let repository = GitRepositoryID(root: fixtureRepoRoot)
    let other = GitRepositoryID(root: "/real/beta")
    for (candidates, offersChoice) in [([repository, other], true), ([repository], false)] {
      let model = GitPanelModel(
        state: .resolved(context(snapshot: snapshot())),
        transient: GitPanelTransientState(
          repositoryCandidates: candidates, repositoryDiscoveryPath: "/link"))
      XCTAssertEqual(model.repositoryPicker.isEnabled, offersChoice)
    }
  }

  func testIgnoredFilesAreExcludedFromVisualBuckets() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: ".build",
                status: .ignored,
                unstagedState: .ignored,
                bucket: .ignored
              ),
              GitChangedFile(
                path: "Sources/App.swift",
                unstagedState: .modified,
                bucket: .unstaged
              ),
            ]
          )
        )
      )
    )

    XCTAssertNil(model.row(path: ".build"))
    XCTAssertEqual(model.sections.map(\.title), ["Tracked"])
    XCTAssertEqual(model.sections.flatMap(\.rows).map(\.path), ["Sources/App.swift"])
  }

  func testIgnoredOnlyRepoShowsCleanState() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: ".env",
                status: .ignored,
                unstagedState: .ignored,
                bucket: .ignored
              )
            ]
          )
        )
      )
    )

    XCTAssertEqual(model.cleanStateTitle, "Working tree is clean")
    XCTAssertEqual(model.sections, [])
  }

  func testChangeRowsExposeGitStatusLetters() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(path: "modified.swift", status: .modified, bucket: .unstaged),
              GitChangedFile(path: "renamed.swift", status: .renamed, bucket: .unstaged),
              GitChangedFile(path: "copied.swift", oldPath: "source.swift", status: .copied, bucket: .unstaged),
              GitChangedFile(path: "deleted.swift", status: .deleted, bucket: .unstaged),
              GitChangedFile(path: "added.swift", status: .added, bucket: .unstaged),
              GitChangedFile(path: "untracked.swift", status: .untracked, bucket: .untracked),
            ]
          )
        )
      )
    )

    XCTAssertEqual(model.row(path: "modified.swift")?.statusCode, "M")
    XCTAssertEqual(model.row(path: "renamed.swift")?.statusCode, "R")
    XCTAssertEqual(model.row(path: "copied.swift")?.statusCode, "C")
    XCTAssertEqual(model.row(path: "deleted.swift")?.statusCode, "D")
    XCTAssertEqual(model.row(path: "added.swift")?.statusCode, "A")
    XCTAssertEqual(model.row(path: "untracked.swift")?.statusCode, "A")
  }

  func testTrackedBucketBuildsFolderTreeWithDerivedCheckboxState() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "Sources/Git/Staged.swift",
                stagedState: .modified,
                unstagedState: .none,
                bucket: .staged
              ),
              GitChangedFile(
                path: "Sources/Git/Unstaged.swift",
                unstagedState: .modified,
                bucket: .unstaged
              ),
              GitChangedFile(
                path: "README.md",
                stagedState: .modified,
                unstagedState: .modified,
                bucket: .partiallyStaged
              ),
            ]
          )
        )
      )
    )

    let tracked = try XCTUnwrap(model.sections.first { $0.id == "tracked" })
    XCTAssertEqual(tracked.tree.map(\.title), ["Sources", "README.md"])

    let sources = try XCTUnwrap(tracked.tree.first)
    XCTAssertTrue(sources.isFolder)
    XCTAssertEqual(sources.checkboxState, .mixed)
    XCTAssertEqual(sources.children.map(\.title), ["Git"])

    let git = try XCTUnwrap(sources.children.first)
    XCTAssertEqual(git.checkboxState, .mixed)
    XCTAssertEqual(git.children.map(\.title), ["Staged.swift", "Unstaged.swift"])
    XCTAssertEqual(git.children.map(\.checkboxState), [.checked, .unchecked])

    let readme = try XCTUnwrap(tracked.tree.last)
    XCTAssertFalse(readme.isFolder)
    XCTAssertEqual(readme.checkboxState, .mixed)
  }

  func testTreeCheckboxRequestsUseOnlyRowsSupportingTheDerivedAction() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "Sources/Git/Staged.swift",
                stagedState: .modified,
                unstagedState: .none,
                bucket: .staged
              ),
              GitChangedFile(
                path: "Sources/Git/Unstaged.swift",
                unstagedState: .modified,
                bucket: .unstaged
              ),
            ]
          )
        )
      )
    )
    let tracked = try XCTUnwrap(model.sections.first { $0.id == "tracked" })
    let sources = try XCTUnwrap(tracked.tree.first)

    XCTAssertEqual(
      model.checkboxRequest(for: sources, sectionID: tracked.id),
      ActionRequest(
        id: "git.stage_folder",
        payload: [
          "path": .string("Sources"),
          "section": .string("tracked"),
        ]
      )
    )
  }

  func testPendingTreeCheckboxesKeepSnapshotStateWithoutRequests() throws {
    let stagedPath = "Sources/Staged.swift"
    let unstagedPath = "Sources/Unstaged.swift"
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: stagedPath,
                stagedState: .modified,
                unstagedState: .none,
                bucket: .staged
              ),
              GitChangedFile(
                path: unstagedPath,
                unstagedState: .modified,
                bucket: .unstaged
              ),
            ]
          )
        )
      ),
      transient: GitPanelTransientState(
        pendingRowOperations: [
          stagedPath: .unstage,
          unstagedPath: .stage,
        ]
      )
    )

    let tracked = try XCTUnwrap(model.sections.first { $0.id == "tracked" })
    let sources = try XCTUnwrap(tracked.tree.first)
    XCTAssertEqual(sources.checkboxState, .mixed)
    XCTAssertNil(model.checkboxRequest(for: sources, sectionID: tracked.id))

    let files = Dictionary(uniqueKeysWithValues: sources.children.map { ($0.id, $0) })
    let staged = try XCTUnwrap(files[stagedPath])
    XCTAssertEqual(staged.checkboxState, .checked)
    XCTAssertNil(model.checkboxRequest(for: staged, sectionID: tracked.id))
    let unstaged = try XCTUnwrap(files[unstagedPath])
    XCTAssertEqual(unstaged.checkboxState, .unchecked)
    XCTAssertNil(model.checkboxRequest(for: unstaged, sectionID: tracked.id))
  }

  func testHeaderSummaryAndBulkActionsUseLatestSafeSnapshot() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            branch: GitBranchSnapshot(
              currentName: "dev",
              upstreamName: "origin/dev",
              aheadCount: 3,
              behindCount: 2
            ),
            changedFiles: [
              GitChangedFile(
                path: "staged.swift",
                stagedState: .modified,
                unstagedState: .none,
                bucket: .staged,
                additions: 4,
                deletions: 1
              ),
              GitChangedFile(
                path: "unstaged.swift",
                unstagedState: .modified,
                bucket: .unstaged,
                additions: 3,
                deletions: 2
              ),
            ]
          )
        )
      )
    )

    XCTAssertEqual(model.branchTitle, "dev")
    XCTAssertEqual(model.aheadCount, 3)
    XCTAssertEqual(model.behindCount, 2)
    XCTAssertEqual(model.additions, 7)
    XCTAssertEqual(model.deletions, 3)
    XCTAssertTrue(model.isStageAllEnabled)
    XCTAssertTrue(model.isUnstageAllEnabled)
    XCTAssertEqual(model.request(for: "git.stage_all"), ActionRequest(id: "git.stage_all"))
    XCTAssertEqual(model.request(for: "git.unstage_all"), ActionRequest(id: "git.unstage_all"))
  }

  func testHeaderTruncatesLongBranchTitleWithEllipsis() {
    let longName = String(repeating: "a", count: 41)
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            branch: GitBranchSnapshot(currentName: longName)
          )
        )
      )
    )

    XCTAssertEqual(model.branchTitle, "\(String(repeating: "a", count: 39))…")
    XCTAssertEqual(model.branchTitle?.count, 40)
  }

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
                objectID: try GitObjectID(
                  "abc123def456abc123def456abc123def456abcd"
                ),
                shortHash: "abc123d",
                authorName: "A",
                subject: "Tighten Git context"
              ),
              GitHistoryEntry(
                objectID: try GitObjectID(
                  "def456abc123def456abc123def456abc123def4"
                ),
                shortHash: "def456a",
                authorName: "B",
                subject: "Add sidebar"
              ),
            ],
            stashes: [
              GitStashEntry(
                ref: "stash@{0}",
                index: 0,
                objectID: try GitObjectID(
                  "fedcba654321fedcba654321fedcba654321fedc"
                ),
                subject: "WIP panel",
                branchName: "main"
              )
            ]
          )
        )
      ),
      transient: GitPanelTransientState(
        commitDraft: "  Commit sidebar  ",
        historyTargetIDs: ["commit-1", "commit-2"],
        stashTargetIDs: ["stash-1"]
      )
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
      ["Tracked", "Untracked", "Conflicts"]
    )
    XCTAssertTrue(model.visibleText.contains("Sources/App.swift"))
    XCTAssertTrue(model.visibleText.contains("+4 -1"))
    XCTAssertTrue(model.visibleText.contains("OldName.swift → NewName.swift"))
    XCTAssertTrue(model.visibleText.contains("Commit sidebar"))
    XCTAssertTrue(model.isCommitEnabled)
    XCTAssertTrue(model.visibleText.contains("Tighten Git context"))
    XCTAssertTrue(model.visibleText.contains("abc123d"))
    XCTAssertTrue(model.visibleText.contains("stash@{0}"))
    XCTAssertTrue(model.visibleText.contains("WIP panel"))
    XCTAssertTrue(model.visibleText.contains("Create PR"))
    XCTAssertTrue(model.visibleText.contains("Unavailable"))

    XCTAssertEqual(
      model.visibleActionIDs,
      [
        "git.open_diff_pane", "git.refresh", "git.unstage_all", "git.stage_file",
        "git.unstage_file", "git.commit",
      ]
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
      model.request(forRowPath: "renamed-new.swift", actionID: "git.open_diff_pane"),
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("renamed-new.swift")])
    )
    XCTAssertEqual(
      model.request(forRowPath: "both.swift", actionID: "git.stage_file"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("both.swift")])
    )
    XCTAssertNil(model.request(forRowPath: "missing.swift", actionID: "git.open_diff_pane"))
  }

  func testUnresolvedConflictHidesStagingWhileResolvedFileMovesToTracked() throws {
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

    XCTAssertEqual(model.row(path: "bucket-conflict.swift")?.actionIDs, [])
    XCTAssertFalse(model.row(path: "bucket-conflict.swift")?.canStage ?? true)
    XCTAssertFalse(model.row(path: "bucket-conflict.swift")?.canUnstage ?? true)
    XCTAssertNil(
      model.request(forRowPath: "bucket-conflict.swift", actionID: "git.stage_file")
    )

    XCTAssertEqual(model.row(path: "resolved-conflict.swift")?.actionIDs, ["git.stage_file"])
    XCTAssertEqual(
      model.request(forRowPath: "resolved-conflict.swift", actionID: "git.stage_file"),
      ActionRequest(
        id: "git.stage_file",
        payload: ["path": .string("resolved-conflict.swift")]
      )
    )
    XCTAssertTrue(
      model.sections.first { $0.id == "tracked" }?.rows.contains {
        $0.path == "resolved-conflict.swift"
      } == true
    )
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

    XCTAssertEqual(model.cleanStateTitle, "Working tree is clean")
    XCTAssertNil(model.cleanStateDetail)
    XCTAssertEqual(model.sections, [])
    XCTAssertEqual(model.visibleText.filter { $0 == "Working tree is clean" }.count, 1)
    XCTAssertFalse(model.visibleText.contains("Staged"))
    XCTAssertFalse(model.visibleText.contains("Unstaged"))
  }

  func testResolvedRepoWithoutSnapshotKeepsControlsAndReportsLoading() throws {
    let model = GitPanelModel(
      state: .resolved(contextWithoutSnapshot()),
      transient: GitPanelTransientState(workingTreeRefreshPhase: .loading)
    )

    XCTAssertEqual(model.statusTitle, "Loading repository…")
    XCTAssertNil(model.workingTreeRefreshMessage)
    XCTAssertFalse(model.hasRepositorySnapshot)
    XCTAssertEqual(model.refreshStateTitle, "Loading")
    XCTAssertNil(model.cleanStateTitle)
    XCTAssertNil(model.cleanStateDetail)
    XCTAssertFalse(model.isCommitEnabled)
    XCTAssertTrue(model.showsCommitControls)
    XCTAssertFalse(model.visibleText.contains("Working tree is clean"))
    XCTAssertFalse(model.visibleText.contains("No changes"))
  }

  func testRevalidationRetainsCachedContentAndScopesHistoryFailures() throws {
    let model = GitPanelModel(
      state: .resolved(
        context(
          snapshot: snapshot(
            changedFiles: [
              GitChangedFile(
                path: "Sources/App.swift",
                unstagedState: .modified,
                bucket: .unstaged
              )
            ],
            recentHistory: [
              GitHistoryEntry(
                objectID: try GitObjectID(
                  "abc123abc123abc123abc123abc123abc123abc1"
                ),
                authorName: "A",
                subject: "Cached commit"
              )
            ],
            stashes: [
              GitStashEntry(
                ref: "stash@{0}",
                index: 0,
                objectID: try GitObjectID(
                  "fedcbaabcdefedcbaabcdefedcbaabcdefedcbaa"
                ),
                subject: "Cached stash"
              )
            ]
          )
        )
      ),
      transient: GitPanelTransientState(
        repositoryKey: fixtureRepoRoot,
        selectedTab: .history,
        selectedPath: "Sources/App.swift",
        expandedNodeIDs: ["section:tracked"],
        scrollAnchor: "Sources/App.swift",
        isRetargeting: true,
        workingTreeRefreshPhase: .revalidating,
        historyRefreshPhase: .failed,
        stashRefreshPhase: .revalidating,
        historyTargetIDs: ["commit-1"],
        stashTargetIDs: ["stash-1"]
      )
    )

    XCTAssertEqual(model.selectedTab, .history)
    XCTAssertTrue(model.isWorkingTreeRefreshing)
    XCTAssertEqual(model.sections.flatMap(\.rows).map(\.path), ["Sources/App.swift"])
    XCTAssertEqual(model.recentHistory.map(\.subject), ["Cached commit"])
    XCTAssertEqual(model.historyRefreshMessage, "History refresh failed. Showing cached data.")
    XCTAssertEqual(model.stashRefreshMessage, "Refreshing stashes…")
    XCTAssertEqual(model.expandedNodeIDs, ["section:tracked"])
    XCTAssertEqual(model.scrollAnchor, "Sources/App.swift")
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

  func testBranchFailureRemainsVisibleAfterPickerDismissal() {
    let failure = GitPanelInlineFailure(
      actionID: "git.switch_branch",
      message: "The branch could not be switched.",
      recovery: "Review the current changes and try again."
    )
    let model = GitPanelModel(
      state: .resolved(context(snapshot: snapshot())),
      transient: GitPanelTransientState(branchInlineNotification: failure)
    )

    XCTAssertEqual(model.branchInlineNotification, failure)
    XCTAssertTrue(model.visibleText.contains(failure.message))
    XCTAssertTrue(model.visibleText.contains(failure.recovery))
  }

  func testAllowedStatesExposeExpectedBaseContent() throws {
    let resolving = GitPanelModel(
      state: .resolving(target: target(localCWD: fixtureRepoRoot + "/Sources"))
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
    XCTAssertEqual(resolved.primaryActionTitle, "Open Diff")
    XCTAssertEqual(resolved.request(for: "git.open_diff_pane"), ActionRequest(id: "git.open_diff_pane"))

    let noBranch = GitPanelModel(state: .resolved(context(snapshotBranch: nil)))
    XCTAssertEqual(noBranch.rows.map(\.label), ["Root", "Source"])
  }

  func testUnavailableStatesExposeExpectedMessagesWithoutActions() {
    let cases: [(GitFocusedRepoUnavailableReason, String, String?)] = [
      (.notARepository, "No repository", "Current folder is not in a Git repository."),
      (.noLocalCWD, "Local folder unavailable", "The focused local terminal has no folder yet."),
      (.noRemoteCWD, "Remote folder unavailable", "The focused SSH terminal has no remote folder yet."),
      (.remoteGitUnavailable, "Remote Git unavailable", "Git could not use the focused SSH session."),
      (.noTerminalContext, "No terminal context", "Focus a terminal pane to resolve Git context."),
      (
        .noFolder, "No folder for this pane",
        "Focus a terminal, file preview, or diff pane to resolve Git context."
      ),
      (.pathMissing, "Local folder missing", "The focused terminal folder is not available."),
      (
        .pathNotAbsolute, "Local folder unavailable", "The focused terminal folder is not absolute."
      ),
      (.gitUnavailable, "Git unavailable", "Git is not available for the focused folder."),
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
      XCTAssertNil(model.request(for: "git.open_diff_pane"))
      XCTAssertFalse(model.showsCommitControls)
    }
  }

  func testUnavailableStateHidesLeftoverDiffFailure() {
    let model = GitPanelModel(
      state: .unavailable(GitFocusedRepoUnavailableState(reason: .remoteGitUnavailable)),
      transient: GitPanelTransientState(workingTreeRefreshPhase: .failed)
    )

    XCTAssertEqual(model.statusTitle, "Remote Git unavailable")
    XCTAssertNil(model.workingTreeRefreshMessage)
  }

  func testResolvingStateKeepsControlsWithoutASnapshot() throws {
    let model = GitPanelModel(
      state: .resolving(target: target(localCWD: fixtureRepoRoot + "/Sources"))
    )

    XCTAssertTrue(model.showsCommitControls)
    XCTAssertFalse(model.hasRepositorySnapshot)
  }

  func testSnapshotMetadataFailureKeepsResolvedContextWithOpenDiffPaneAffordance() throws {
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
    XCTAssertEqual(model.primaryActionTitle, "Open Diff")
    XCTAssertEqual(model.request(for: "git.open_diff_pane"), ActionRequest(id: "git.open_diff_pane"))
    XCTAssertTrue(model.visibleActionIDs.contains("git.refresh"))
  }

  func testUnplannedRunnableGitActionsAreAbsent() throws {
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
      "Discard", "Amend", "GitHub", "diff", "checkout", "reset",
    ]
    let forbiddenActions: [ActionID] = [
      "git.stage", "git.unstage", "git.discard_selected", "git.amend", "git.stash",
      "github.open_pr", "git.checkout", "git.reset",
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

  func testGitPanelViewExposesOpenDiffPaneActionForDispatch() throws {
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
    XCTAssertEqual(model.primaryActionTitle, "Open Diff")
    XCTAssertTrue(model.visibleActionIDs.contains("git.open_diff_pane"))

    if let request = model.openDiffPaneRequest() {
      _ = view.dispatch(request)
    }

    XCTAssertEqual(dispatchedRequests, [ActionRequest(id: "git.open_diff_pane")])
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
      localCWD: fixtureRepoRoot + "/Sources",
      cwdSource: .shellReported,
      terminalProviderGeneration: 4,
      repositoryID: GitRepositoryID(root: fixtureRepoRoot),
      repoRoot: fixtureRepoRoot,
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
      repositoryID: GitRepositoryID(root: fixtureRepoRoot),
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
