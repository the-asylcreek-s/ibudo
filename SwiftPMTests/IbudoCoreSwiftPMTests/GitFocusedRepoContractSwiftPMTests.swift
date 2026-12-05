import Foundation
import IbudoCore
import Testing

@Suite("GitFocusedRepoContractSwiftPMTests")
struct GitFocusedRepoContractSwiftPMTests {
  @Test
  func focusedUnavailableReasonsUseStableRawValues() {
    #expect(
      GitFocusedRepoUnavailableReason.allCases.map(\.rawValue) == [
        "no_terminal_context",
        "no_folder",
        "no_local_cwd",
        "no_remote_cwd",
        "remote_git_unavailable",
        "workspace_server_unavailable",
        "path_missing",
        "path_not_absolute",
        "not_a_repository",
        "git_unavailable",
        "repo_unavailable",
        "refresh_failed",
        "stale_result",
      ])
  }

  @Test
  func focusedTargetAndStateRoundTripThroughCodable() throws {
    let target = GitFocusedRepoTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 2,
      localCWD: "/Users/asyl/project",
      cwdSource: .shellReported,
      terminalProviderGeneration: 9
    )
    let state = GitFocusedRepoState.resolving(target: target, requestID: GitRequestID("request-1"))

    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(GitFocusedRepoState.self, from: data)

    #expect(decoded == state)
  }

  @Test
  func resolvedContextCanonicalizesRepoRootAndCarriesActionProjectionValues() throws {
    let context = GitFocusedRepoContext(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 1,
      localCWD: "/Users/asyl/project/Sources",
      cwdSource: .shellReported,
      terminalProviderGeneration: 12,
      repositoryID: GitRepositoryID(root: "/Users/asyl/project/./"),
      repoRoot: "/Users/asyl/project/./",
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: "/Users/asyl/project"),
        displayName: "project",
        branch: GitBranchSnapshot(currentName: "main"),
        workingTree: GitWorkingTreeSnapshot(
          statusBuckets: [.staged, .unstaged],
          changedFiles: []
        ),
        availability: GitRepositoryAvailability(state: .available)
      ),
      resolvedAt: Date(timeIntervalSince1970: 10),
      requestID: GitRequestID("request-1"),
      contextGeneration: 4
    )

    let data = try JSONEncoder().encode(GitFocusedRepoState.resolved(context))
    let decoded = try JSONDecoder().decode(GitFocusedRepoState.self, from: data)

    #expect(context.repoRoot == "/Users/asyl/project")
    #expect(context.repositoryID == GitRepositoryID(root: "/Users/asyl/project"))
    #expect(context.snapshot?.branch.currentName == "main")
    #expect(context.snapshot?.workingTree.hasStagedChanges == true)
    #expect(context.snapshot?.workingTree.hasUnstagedChanges == true)
    #expect(decoded == .resolved(context))
  }

  @Test
  func diffPaneContextDefaultsToCapturedWorkingTreeIntent() throws {
    let context = DiffPaneContext(
      repoRoot: "/Users/asyl/project/./",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"
    )

    #expect(context.repoRoot == "/Users/asyl/project")
    #expect(context.repositoryID == GitRepositoryID(root: "/Users/asyl/project"))
    #expect(context.openedFromPanelMode == .git)
    #expect(context.selectedFile == nil)
    #expect(context.capturedSource == .uncommitted)
    #expect(context.displayMode == .unified)
    #expect(context.rendererRestoreState == DiffPaneRendererRestoreState())

    let data = try JSONEncoder().encode(context)
    let decoded = try JSONDecoder().decode(DiffPaneContext.self, from: data)

    #expect(decoded == context)
  }

  @Test
  func diffPaneContextUsesExplicitRepositoryIdentityAndItsCanonicalRoot() {
    let context = DiffPaneContext(
      repoRoot: "/Users/asyl/project/./",
      repositoryID: GitRepositoryID(root: "/Users/asyl/other-project/./"),
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"
    )

    #expect(context.repoRoot == "/Users/asyl/other-project")
    #expect(context.repositoryID == GitRepositoryID(root: "/Users/asyl/other-project"))
  }

  @Test
  func gitAvailabilityAndErrorsMapIntoFocusedUnavailableReasons() {
    #expect(
      GitAvailabilityReason.remoteGitUnavailable.focusedRepoUnavailableReason
        == .remoteGitUnavailable
    )
    #expect(GitAvailabilityReason.pathMissing.focusedRepoUnavailableReason == .pathMissing)
    #expect(GitAvailabilityReason.operationBusy.focusedRepoUnavailableReason == .repoUnavailable)

    let error = GitContractError(
      code: .staleResult,
      diagnosticCode: "git_context_stale",
      retrySuitability: .notRetryable,
      message: "Ignored stale Git context result."
    )

    #expect(error.focusedRepoUnavailableReason == .staleResult)
  }

  @Test
  func refreshErrorsMapGenericFailuresToRefreshFailedAndPreserveStaleResult() {
    let commandFailed = GitContractError(
      code: .commandFailed,
      operationFamily: .refresh,
      diagnosticCode: "git_refresh_failed",
      retrySuitability: .retryable,
      message: "Refresh failed."
    )
    let staleResult = GitContractError(
      code: .staleResult,
      operationFamily: .refresh,
      diagnosticCode: "git_refresh_stale",
      retrySuitability: .notRetryable,
      message: "Ignored stale refresh result."
    )

    #expect(commandFailed.focusedRepoUnavailableReason == .refreshFailed)
    #expect(staleResult.focusedRepoUnavailableReason == .staleResult)
  }

  @Test
  func refreshContextMapsGenericReadFailuresToRefreshFailedOnlyInRefreshContext() {
    for family in [GitOperationFamily.status, .history, .stash] {
      let error = GitContractError(
        code: .repoUnavailable,
        operationFamily: family,
        diagnosticCode: "git_repo_unavailable",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) read failed."
      )

      #expect(error.focusedRepoUnavailableReason == .repoUnavailable)
      #expect(error.focusedRepoUnavailableReasonForRefreshContext == .refreshFailed)
    }
  }

  @Test
  func refreshContextPreservesSpecificUnavailableReasons() {
    let specificCodes: [(GitErrorCode, GitFocusedRepoUnavailableReason)] = [
      (.staleResult, .staleResult),
      (.pathMissing, .pathMissing),
      (.pathNotAbsolute, .pathNotAbsolute),
      (.notARepository, .notARepository),
      (.gitUnavailable, .gitUnavailable),
      (.remoteGitUnavailable, .remoteGitUnavailable),
    ]

    for (code, reason) in specificCodes {
      let error = GitContractError(
        code: code,
        operationFamily: .status,
        diagnosticCode: code.rawValue,
        retrySuitability: .retryable,
        message: code.rawValue
      )

      #expect(error.focusedRepoUnavailableReasonForRefreshContext == reason)
    }
  }
}
