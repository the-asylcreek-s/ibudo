import Foundation
import IbudoCore
import Testing

@Suite("GitContractSwiftPMTests")
struct GitContractSwiftPMTests {
  @Test
  func statusBucketsAndOperationFamiliesUseStableRawValues() {
    #expect(
      GitStatusBucket.allCases.map(\.rawValue) == [
        "staged", "unstaged", "untracked", "conflicted", "renamed", "deleted", "ignored",
        "partially_staged",
      ])
    #expect(
      GitOperationFamily.allCases.map(\.rawValue) == [
        "refresh", "status", "diff", "stage", "unstage", "discard", "resolve", "commit", "branch",
        "history", "stash", "remote",
      ])
    #expect(
      GitAvailabilityReason.allCases.map(\.rawValue) == [
        "git_unavailable", "path_not_absolute", "path_missing", "not_a_repository",
        "repo_unavailable", "remote_git_unavailable", "operation_busy",
      ])
    #expect(
      GitRetrySuitability.allCases.map(\.rawValue) == [
        "retryable", "not_retryable", "retry_after_user_action",
      ])
    #expect(
      GitErrorCode.allCases.map(\.rawValue) == [
        "git_unavailable", "path_not_absolute", "path_missing", "not_a_repository",
        "repo_unavailable", "command_failed", "parse_failed", "timeout", "cancelled",
        "stale_result",
        "remote_git_unavailable", "operation_busy",
      ])
  }

  @Test
  func refreshRequestCarriesDownstreamIdentityWithoutRuntimeTypes() {
    let request = GitRefreshRequest(
      repoRoot: "/Users/asyl/project",
      requestID: GitRequestID("request-1"),
      refreshGeneration: 3,
      operationID: GitOperationID("operation-1"),
      workspaceID: WorkspaceID("workspace-1"),
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      panelMode: "changes",
      diffSource: "working_tree"
    )

    #expect(request.repoRoot == "/Users/asyl/project")
    #expect(request.requestID.rawValue == "request-1")
    #expect(request.refreshGeneration == 3)
    #expect(request.operationID?.rawValue == "operation-1")
    #expect(request.workspaceID == WorkspaceID("workspace-1"))
    #expect(request.workspaceTabID == WorkspaceTabID("tab-1"))
    #expect(request.paneContentID == PaneContentID("pane-1"))
    #expect(request.panelMode == "changes")
    #expect(request.diffSource == "working_tree")
  }

  @Test
  func repositorySnapshotModelsBranchWorkingTreeHistoryStashCacheAndPendingOperations() throws {
    let updatedAt = Date(timeIntervalSince1970: 1_780_000_000)
    let changedFile = GitChangedFile(
      path: "Sources/App.swift",
      oldPath: "Sources/OldApp.swift",
      status: .renamed,
      stagedState: .renamed,
      unstagedState: .modified,
      bucket: .partiallyStaged,
      conflict: GitFileConflict(
        kind: .bothModified, oursPath: "Sources/App.swift", theirsPath: nil),
      additions: 12,
      deletions: 4
    )
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/Users/asyl/project"),
      displayName: "project",
      branch: GitBranchSnapshot(
        currentName: "main",
        upstreamName: "origin/main",
        aheadCount: 1,
        behindCount: 2,
        isDetached: false
      ),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main",
          displayName: "main",
          kind: .local,
          objectID: try GitObjectID("abcdef123456abcdef123456abcdef123456abcd"),
          upstreamFullRefName: "refs/remotes/origin/main",
          upstreamDisplayName: "origin/main",
          isCurrent: true
        )
      ],
      workingTree: GitWorkingTreeSnapshot(
        statusBuckets: [.staged, .unstaged, .untracked, .conflicted, .renamed, .partiallyStaged],
        changedFiles: [changedFile]
      ),
      recentHistory: [
        GitHistoryEntry(
          objectID: try GitObjectID("abcdef123456abcdef123456abcdef123456abcd"),
          parents: ["123456abcdef"],
          shortHash: "abcdef1",
          authorName: "A",
          authorEmail: "a@example.com",
          authoredAt: updatedAt,
          subject: "Add core git contracts"
        )
      ],
      stashes: [
        GitStashEntry(
          ref: "stash@{0}",
          index: 0,
          objectID: try GitObjectID("fedcba654321fedcba654321fedcba654321fedc"),
          subject: "WIP on main",
          branchName: "main",
          createdAt: updatedAt
        )
      ],
      availability: GitRepositoryAvailability(state: .available),
      cacheFreshness: GitCacheFreshness(updatedAt: updatedAt, staleAfter: 30),
      pendingOperations: [
        GitPendingOperation(
          id: GitOperationID("operation-1"),
          family: .refresh,
          requestID: GitRequestID("request-1"),
          repoRoot: "/Users/asyl/project",
          startedAt: updatedAt
        )
      ]
    )

    #expect(snapshot.repositoryID.root == "/Users/asyl/project")
    #expect(snapshot.displayName == "project")
    #expect(snapshot.branch.currentName == "main")
    #expect(snapshot.branches.first?.fullRefName == "refs/heads/main")
    #expect(snapshot.workingTree.hasChanges)
    #expect(snapshot.workingTree.hasStagedChanges)
    #expect(snapshot.workingTree.hasUnstagedChanges)
    #expect(snapshot.workingTree.hasUntrackedChanges)
    #expect(snapshot.workingTree.hasConflicts)
    #expect(snapshot.workingTree.changedFiles.first == changedFile)
    #expect(changedFile.status == .renamed)
    #expect(changedFile.stagedState == .renamed)
    #expect(changedFile.unstagedState == .modified)
    #expect(changedFile.bucket == .partiallyStaged)
    #expect(changedFile.partiallyStaged)
    #expect(changedFile.conflict?.kind == .bothModified)
    #expect(snapshot.recentHistory.first?.hash == "abcdef123456abcdef123456abcdef123456abcd")
    #expect(snapshot.recentHistory.first?.parents == ["123456abcdef"])
    #expect(snapshot.recentHistory.first?.shortHash == "abcdef1")
    #expect(snapshot.recentHistory.first?.authorName == "A")
    #expect(snapshot.recentHistory.first?.authorEmail == "a@example.com")
    #expect(snapshot.recentHistory.first?.authoredAt == updatedAt)
    #expect(snapshot.recentHistory.first?.subject == "Add core git contracts")
    #expect(snapshot.stashes.first?.ref == "stash@{0}")
    #expect(snapshot.stashes.first?.index == 0)
    #expect(snapshot.stashes.first?.hash == "fedcba654321fedcba654321fedcba654321fedc")
    #expect(snapshot.stashes.first?.subject == "WIP on main")
    #expect(snapshot.availability.state == .available)
    #expect(snapshot.cacheFreshness?.isStale(at: updatedAt.addingTimeInterval(31)) == true)
    #expect(snapshot.pendingOperations.first?.family == .refresh)
  }

  @Test
  func repositorySnapshotDecodesMissingBranchListAsEmptyRebuildableState() throws {
    let data = Data(
      """
      {
        "repositoryID": {"root": "/tmp/project"},
        "displayName": "project",
        "branch": {
          "aheadCount": 0,
          "behindCount": 0,
          "isDetached": true
        },
        "workingTree": {"statusBuckets": [], "changedFiles": []},
        "recentHistory": [],
        "stashes": [],
        "availability": {"state": "available"},
        "pendingOperations": []
      }
      """.utf8
    )

    let snapshot = try JSONDecoder().decode(GitRepositorySnapshot.self, from: data)

    #expect(snapshot.branches.isEmpty)
    #expect(snapshot.branch.isDetached)
  }

  @Test
  func changedFilePartiallyStagedUsesCanonicalBucketOnly() {
    let stagedWithUnstagedState = GitChangedFile(
      path: "Sources/App.swift",
      status: .modified,
      stagedState: .modified,
      unstagedState: .modified,
      bucket: .staged
    )
    let partiallyStaged = GitChangedFile(
      path: "Sources/App.swift",
      status: .modified,
      stagedState: .modified,
      unstagedState: .modified,
      bucket: .partiallyStaged
    )

    #expect(stagedWithUnstagedState.partiallyStaged == false)
    #expect(partiallyStaged.partiallyStaged == true)
  }

  @Test
  func pendingOperationCarriesRetrySuitability() {
    let pending = GitPendingOperation(
      id: GitOperationID("operation"),
      family: .commit,
      requestID: GitRequestID("request"),
      repoRoot: "/repo",
      startedAt: Date(timeIntervalSince1970: 10),
      retrySuitability: .notRetryable
    )

    #expect(pending.id == GitOperationID("operation"))
    #expect(pending.family == .commit)
    #expect(pending.requestID == GitRequestID("request"))
    #expect(pending.repoRoot == "/repo")
    #expect(pending.startedAt == Date(timeIntervalSince1970: 10))
    #expect(pending.retrySuitability == .notRetryable)
  }

  @Test
  func structuredErrorsExposeStableCodesRetrySuitabilityAndBoundedDiagnostics() {
    #expect(GitErrorCode.gitUnavailable.rawValue == "git_unavailable")
    #expect(GitErrorCode.pathNotAbsolute.rawValue == "path_not_absolute")
    #expect(GitErrorCode.pathMissing.rawValue == "path_missing")
    #expect(GitErrorCode.notARepository.rawValue == "not_a_repository")
    #expect(GitErrorCode.repoUnavailable.rawValue == "repo_unavailable")
    #expect(GitErrorCode.commandFailed.rawValue == "command_failed")
    #expect(GitErrorCode.parseFailed.rawValue == "parse_failed")
    #expect(GitErrorCode.timeout.rawValue == "timeout")
    #expect(GitErrorCode.cancelled.rawValue == "cancelled")
    #expect(GitErrorCode.staleResult.rawValue == "stale_result")
    #expect(GitErrorCode.remoteGitUnavailable.rawValue == "remote_git_unavailable")
    #expect(GitErrorCode.operationBusy.rawValue == "operation_busy")

    let error = GitContractError(
      code: .commandFailed,
      repoRoot: "/Users/asyl/project",
      originalPath: "/Users/asyl/project",
      operationFamily: .status,
      diagnosticCode: "git_status_failed",
      retrySuitability: .retryable,
      message: String(repeating: "x", count: 400),
      redactedCommandSummary: "git status --short"
    )

    #expect(error.code == .commandFailed)
    #expect(error.repoRoot == "/Users/asyl/project")
    #expect(error.originalPath == "/Users/asyl/project")
    #expect(error.operationFamily == .status)
    #expect(error.diagnosticCode == "git_status_failed")
    #expect(error.retrySuitability == .retryable)
    #expect(error.message.count == GitContractError.maxMessageLength)
    #expect(error.redactedCommandSummary == "git status --short")
  }
}
