import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelBranchPickerTests: XCTestCase {
  func testLargeProjectionPreservesAllRemoteActions() throws {
    let branches = try [pickerBranch("refs/heads/main", "main", .local)]
      + (0..<1691).map { index in
        let remote = index.isMultiple(of: 2) ? "origin" : "upstream"
        return try pickerBranch(
          "refs/remotes/\(remote)/topic/\(index)", "topic/\(index)",
          .remoteTracking, remote: remote)
      }
    let context = pickerContext(branch: GitBranchSnapshot(currentName: "main"), branches: branches)
    let start = ProcessInfo.processInfo.systemUptime
    let model = GitBranchPickerModel(state: .resolved(context))
    print("Branch picker projection: \(branches.count) branches in \(ProcessInfo.processInfo.systemUptime - start)s")
    XCTAssertEqual(model.rows.count, branches.count)
    XCTAssertEqual(model.rows.first?.title, "main")
    XCTAssertEqual(Set(model.rows.map(\.id)), Set(branches.map(\.fullRefName)))
    for row in model.rows.dropFirst() {
      XCTAssertEqual(row.primaryRequest?.id, "git.checkout_remote_branch")
      XCTAssertEqual(row.primaryRequest?.payload["remote_full_ref_name"], .string(row.id))
      XCTAssertEqual(row.secondaryRequest?.id, "git.open_checkout_remote_branch_modal")
    }
  }

  func testSynchronousProjectionSurvivesCancelledTask() async throws {
    let context = pickerContext(
      branch: GitBranchSnapshot(),
      branches: [try pickerBranch("refs/remotes/origin/topic", "topic", .remoteTracking, remote: "origin")])
    let task = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return GitBranchPickerModel(state: .resolved(context)).rows
    }
    let rows = await task.value
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows.first?.primaryRequest?.id, "git.checkout_remote_branch")
  }

  func testRowsPutCurrentFirstThenSortIntegratedLocalAndRemoteNames() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [
            try pickerBranch(
              "refs/remotes/origin/alpha",
              "alpha",
              .remoteTracking,
              remote: "origin"
            ),
            try pickerBranch("refs/heads/topic", "topic", .local),
            try pickerBranch("refs/heads/main", "main", .local, current: true),
            try pickerBranch(
              "refs/heads/linked",
              "linked",
              .local,
              worktree: "/worktrees/linked"
            ),
          ]
        )
      )
    )

    XCTAssertEqual(model.rows.map(\.title), ["main", "origin/alpha", "linked", "topic"])
    XCTAssertEqual(
      model.rows.map(\.iconName),
      ["checkmark", "cloud.fill", "suitcase.fill", "arrow.trianglehead.branch"]
    )
    XCTAssertEqual(model.rows.flatMap(\.trailingLabels), [])
  }

  func testPrimaryActivationClosesCurrentRowAndDispatchesOtherRows() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [
            try pickerBranch("refs/heads/main", "main", .local, current: true),
            try pickerBranch("refs/heads/topic", "topic", .local),
          ]
        )
      )
    )

    XCTAssertEqual(model.rows[0].primaryActivation, .closePicker)
    guard case .dispatch(let request) = model.rows[1].primaryActivation else {
      return XCTFail("Expected the non-current row to dispatch")
    }
    XCTAssertEqual(request.id, "git.switch_branch")
  }

  func testAuthoritativeStatusOverridesRetainedCurrentMetadata() throws {
    let attached = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "topic"),
          branches: [
            try pickerBranch("refs/heads/main", "main", .local, current: true),
            try pickerBranch("refs/heads/topic", "topic", .local),
          ]
        )
      )
    )

    XCTAssertEqual(attached.rows.map(\.title), ["topic", "main"])
    XCTAssertEqual(attached.rows.map(\.iconName), ["checkmark", "arrow.trianglehead.branch"])
    XCTAssertEqual(attached.rows.map(\.isCurrent), [true, false])
    XCTAssertEqual(attached.rows[0].accessibilityLabel, "topic, current branch")
    XCTAssertEqual(attached.rows[1].accessibilityLabel, "main, local branch")

    let detached = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(isDetached: true),
          branches: [
            try pickerBranch("refs/heads/main", "main", .local, current: true)
          ]
        )
      )
    )
    XCTAssertEqual(detached.rows.map(\.iconName), ["arrow.trianglehead.branch"])
    XCTAssertEqual(detached.rows.map(\.isCurrent), [false])
    XCTAssertEqual(detached.rows[0].accessibilityLabel, "main, local branch")
  }

  func testFilteringAndExactCreateRequestPreserveSubmittedQuery() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [
            try pickerBranch("refs/heads/main", "main", .local, current: true),
            try pickerBranch(
              "refs/remotes/origin/topic", "topic", .remoteTracking, remote: "origin"),
          ]
        )
      )
    )

    XCTAssertEqual(model.filteredRows(query: "TOP").map(\.title), ["origin/topic"])
    XCTAssertNil(model.createRequest(query: "main"))
    XCTAssertNil(model.createRequest(query: " origin/topic "))
    XCTAssertEqual(
      model.createRequest(query: "feature/exact"),
      ActionRequest(
        id: "git.create_branch",
        payload: [
          "repository_id": .string("/repo"),
          "name": .string("feature/exact"),
        ]
      )
    )
  }

  func testUpstreamOnlySearchMatchSuppressesCreateAffordance() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [
            try pickerBranch(
              "refs/heads/topic",
              "topic",
              .local,
              upstreamFullRefName: "refs/remotes/origin/deleted-topic",
              upstreamDisplayName: "origin/deleted-topic"
            )
          ]
        )
      )
    )

    XCTAssertEqual(model.filteredRows(query: "deleted-topic").map(\.title), ["topic"])
    XCTAssertNil(model.createRequest(query: "deleted-topic"))
  }

  func testRowPolicyBuildsExactPrimaryAndSecondaryRequests() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [
            try pickerBranch("refs/heads/main", "main", .local, current: true),
            try pickerBranch("refs/heads/topic", "topic", .local),
            try pickerBranch(
              "refs/remotes/upstream/remote-topic",
              "remote-topic",
              .remoteTracking,
              remote: "upstream"
            ),
          ]
        )
      )
    )
    let current = try XCTUnwrap(model.rows.first { $0.title == "main" })
    let local = try XCTUnwrap(model.rows.first { $0.title == "topic" })
    let remote = try XCTUnwrap(model.rows.first { $0.title == "upstream/remote-topic" })

    XCTAssertNil(current.primaryRequest)
    XCTAssertEqual(current.secondaryRequest?.id, "git.open_rename_current_branch_modal")
    XCTAssertEqual(local.primaryRequest?.id, "git.switch_branch")
    XCTAssertEqual(local.secondaryRequest?.id, "git.delete_branch")
    XCTAssertEqual(remote.primaryRequest?.id, "git.checkout_remote_branch")
    XCTAssertEqual(remote.secondaryRequest?.id, "git.open_checkout_remote_branch_modal")
  }

  func testSameUpstreamRemoteRespectsResolvedLocalAvailability() throws {
    func model(currentName: String, worktree: String? = nil) throws -> GitBranchPickerModel {
      GitBranchPickerModel(
        state: .resolved(
          pickerContext(
            branch: GitBranchSnapshot(currentName: currentName),
            branches: [
              try pickerBranch(
                "refs/heads/topic",
                "topic",
                .local,
                upstreamFullRefName: "refs/remotes/origin/topic",
                worktree: worktree
              ),
              try pickerBranch(
                "refs/remotes/origin/topic",
                "topic",
                .remoteTracking,
                remote: "origin"
              ),
            ]
          )
        )
      )
    }

    let current = try XCTUnwrap(
      model(currentName: "topic").rows.first { $0.title == "origin/topic" }
    )
    XCTAssertNil(current.primaryRequest)
    XCTAssertEqual(current.secondaryRequest?.id, "git.open_checkout_remote_branch_modal")

    let occupied = try XCTUnwrap(
      model(currentName: "main", worktree: "/worktrees/topic").rows.first {
        $0.title == "origin/topic"
      }
    )
    XCTAssertNil(occupied.primaryRequest)
    XCTAssertEqual(occupied.secondaryRequest?.id, "git.open_checkout_remote_branch_modal")
  }

  func testProjectionCoversLoadingDetachedPendingFailureAndUnavailableStates() throws {
    XCTAssertEqual(
      GitBranchPickerModel(
        state: .resolving(
          target: GitFocusedRepoTarget(
            workspaceID: "workspace",
            workspaceTabID: "tab",
            sourcePaneContentID: "pane",
            sourcePaneTitle: "Terminal",
            sourcePaneIndex: 1,
            localCWD: "/repo",
            cwdSource: .shellReported,
            terminalProviderGeneration: 1
          )
        )
      ).state,
      .firstLoad
    )

    let detached = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(isDetached: true, detachedHeadOID: "abc"),
          branches: []
        )
      )
    )
    XCTAssertEqual(detached.state, .detached)

    let pending = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      ),
      transient: GitPanelTransientState(isBranchMutationPending: true)
    )
    XCTAssertEqual(pending.state, .pendingMutation)
    XCTAssertTrue(pending.rows.allSatisfy { !$0.mutationsEnabled })
    XCTAssertNil(pending.createRequest(query: "feature/new"))

    let failed = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      ),
      transient: GitPanelTransientState(
        branchInlineNotification: GitPanelInlineFailure(
          actionID: "git.switch_branch",
          message: "Branch changed externally.",
          recovery: "Refresh and try again."
        )
      )
    )
    XCTAssertEqual(failed.state, .retainedFailure)
    XCTAssertEqual(failed.failure?.message, "Branch changed externally.")

    let branchRevalidating = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      ),
      transient: GitPanelTransientState(branchRefreshPhase: .revalidating)
    )
    XCTAssertEqual(branchRevalidating.state, .revalidating)

    let branchLoading = GitBranchPickerModel(
      state: .resolved(
        pickerContext(branch: GitBranchSnapshot(), branches: [])
      ),
      transient: GitPanelTransientState(branchRefreshPhase: .loading)
    )
    XCTAssertEqual(branchLoading.state, .firstLoad)

    let branchReadFailed = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      ),
      transient: GitPanelTransientState(branchRefreshPhase: .failed)
    )
    XCTAssertEqual(branchReadFailed.state, .retainedFailure)

    let workingTreeRevalidating = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      ),
      transient: GitPanelTransientState(workingTreeRefreshPhase: .revalidating)
    )
    XCTAssertEqual(workingTreeRevalidating.state, .noRemoteBranches)

    let remoteOnly = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(),
          branches: [
            try pickerBranch(
              "refs/remotes/origin/main",
              "main",
              .remoteTracking,
              remote: "origin"
            )
          ]
        )
      )
    )
    XCTAssertEqual(remoteOnly.state, .noLocalBranches)

    let remoteUnavailable = GitBranchPickerModel(
      state: .unavailable(GitFocusedRepoUnavailableState(reason: .remoteGitUnavailable))
    )
    XCTAssertEqual(remoteUnavailable.state, .remoteUnavailable)
    XCTAssertFalse(remoteUnavailable.mutationsEnabled)
    XCTAssertNil(remoteUnavailable.createRequest(query: "feature/new"))

    let repositoryUnavailable = GitBranchPickerModel(
      state: .unavailable(GitFocusedRepoUnavailableState(reason: .repoUnavailable))
    )
    XCTAssertEqual(repositoryUnavailable.state, .repositoryUnavailable)
    XCTAssertFalse(repositoryUnavailable.mutationsEnabled)
    XCTAssertNil(repositoryUnavailable.createRequest(query: "feature/new"))
  }

  func testLayoutAndFocusContractKeepFooterFixedBelowBoundedList() {
    XCTAssertEqual(GitBranchPickerLayout.sections, [.header, .boundedList, .fixedSearchFooter])
    XCTAssertEqual(GitBranchPickerLayout.initialFocus, .searchFooter)
    XCTAssertEqual(GitBranchPickerLayout.maximumListHeight(availableHeight: 900), 420)
    XCTAssertEqual(GitBranchPickerLayout.maximumListHeight(availableHeight: 300), 180)
  }

  func testRefreshControlTracksBranchRefreshAndMutationAvailability() throws {
    let context = pickerContext(
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
    )
    let ready = GitBranchPickerModel(state: .resolved(context))
    XCTAssertFalse(ready.isRefreshing)
    XCTAssertEqual(ready.refreshRequest, ActionRequest(id: "git.refresh"))

    let revalidating = GitBranchPickerModel(
      state: .resolved(context),
      transient: GitPanelTransientState(branchRefreshPhase: .revalidating)
    )
    XCTAssertTrue(revalidating.isRefreshing)
    XCTAssertNil(revalidating.refreshRequest)

    let pendingMutation = GitBranchPickerModel(
      state: .resolved(context),
      transient: GitPanelTransientState(isBranchMutationPending: true)
    )
    XCTAssertFalse(pendingMutation.isRefreshing)
    XCTAssertNil(pendingMutation.refreshRequest)

    let workingTreeRevalidating = GitBranchPickerModel(
      state: .resolved(context),
      transient: GitPanelTransientState(workingTreeRefreshPhase: .revalidating)
    )
    XCTAssertFalse(workingTreeRevalidating.isRefreshing)
    XCTAssertEqual(
      workingTreeRevalidating.refreshRequest,
      ActionRequest(id: "git.refresh")
    )
  }

  func testMutationAndRevalidationStatesDoNotAddListMessages() throws {
    let context = pickerContext(
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
    )
    let pendingMutation = GitBranchPickerModel(
      state: .resolved(context),
      transient: GitPanelTransientState(isBranchMutationPending: true)
    )
    XCTAssertNil(pendingMutation.listMessage)

    let revalidating = GitBranchPickerModel(
      state: .resolved(context),
      transient: GitPanelTransientState(branchRefreshPhase: .revalidating)
    )
    XCTAssertNil(revalidating.listMessage)

    let firstLoad = GitBranchPickerModel(
      state: .resolved(pickerContext(branch: GitBranchSnapshot(), branches: [])),
      transient: GitPanelTransientState(branchRefreshPhase: .loading)
    )
    XCTAssertEqual(firstLoad.listMessage, "Loading branches…")
  }

  func testCompletionResolutionWaitsForActualOutcomeAndRetainsDeleteOrFailure() {
    let switchRequest = ActionRequest(id: "git.switch_branch")
    XCTAssertEqual(
      GitBranchPickerCompletionResolution.resolve(
        request: switchRequest,
        result: .succeeded(ActionDispatchReceipt(actionID: switchRequest.id))
      ),
      GitBranchPickerCompletionResolution(closesPicker: true, feedback: nil)
    )

    let deleteRequest = ActionRequest(id: "git.delete_branch")
    XCTAssertEqual(
      GitBranchPickerCompletionResolution.resolve(
        request: deleteRequest,
        result: .succeeded(ActionDispatchReceipt(actionID: deleteRequest.id))
      ),
      GitBranchPickerCompletionResolution(closesPicker: false, feedback: nil)
    )

    XCTAssertEqual(
      GitBranchPickerCompletionResolution.resolve(
        request: switchRequest,
        result: .unavailable(
          ActionUnavailable(
            reason: "Captured repository changed.",
            diagnosticCode: "git_context_stale"
          )
        )
      ),
      GitBranchPickerCompletionResolution(
        closesPicker: false,
        feedback: "Captured repository changed."
      )
    )
  }

  func testCancelledNativeConfirmationKeepsPickerWithoutRepeatingQuestion() {
    let request = ActionRequest(id: "git.delete_branch")
    let result = ActionDispatchResult.requiresConfirmation(ActionConfirmationPrompt(
      id: "cancelled-delete", title: "Delete branch?",
      message: "Delete branch flow-delete-two?", destructive: true
    ))
    XCTAssertEqual(
      GitBranchPickerCompletionResolution.resolve(request: request, result: result),
      GitBranchPickerCompletionResolution(closesPicker: false, feedback: nil)
    )
  }

  func testDirectBranchSwitchesClosePickerImmediatelyAfterDispatch() {
    XCTAssertTrue(
      GitBranchPickerCompletionResolution.closesImmediately(
        ActionRequest(id: "git.switch_branch")
      )
    )
    XCTAssertFalse(
      GitBranchPickerCompletionResolution.closesImmediately(
        ActionRequest(id: "git.create_branch")
      )
    )
    XCTAssertTrue(
      GitBranchPickerCompletionResolution.closesImmediately(
        ActionRequest(id: "git.checkout_remote_branch")
      )
    )
    XCTAssertFalse(
      GitBranchPickerCompletionResolution.closesImmediately(
        ActionRequest(id: "git.open_checkout_remote_branch_modal")
      )
    )
    XCTAssertFalse(
      GitBranchPickerCompletionResolution.closesImmediately(
        ActionRequest(id: "git.delete_branch")
      )
    )
  }

  func testPickerIdentityCapturesRepositoryWorkspaceTabPaneAndGeneration() throws {
    let model = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(currentName: "main"),
          branches: [try pickerBranch("refs/heads/main", "main", .local, current: true)]
        )
      )
    )
    let identity = try XCTUnwrap(model.identity)
    let context = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane"),
      repo: RepoActionContext(root: "/repo", contextGeneration: 7)
    )

    XCTAssertTrue(identity.matches(context))
    var staleContext = context
    staleContext.repo = RepoActionContext(root: "/repo", contextGeneration: 8)
    XCTAssertFalse(identity.matches(staleContext))
  }

  func testKeyboardSelectionReconcilesBeforeReturnWhenSelectedRowDisappears() throws {
    let initial = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(),
          branches: [
            try pickerBranch("refs/heads/alpha", "alpha", .local),
            try pickerBranch("refs/heads/topic", "topic", .local),
          ]
        )
      )
    )
    let refreshed = GitBranchPickerModel(
      state: .resolved(
        pickerContext(
          branch: GitBranchSnapshot(),
          branches: [
            try pickerBranch("refs/heads/alpha", "alpha", .local)
          ]
        )
      )
    )
    var selection = GitBranchPickerKeyboardSelection()
    selection.reconcile(rows: initial.rows)
    selection.move(by: 1, rows: initial.rows)
    XCTAssertEqual(selection.selectedID, "refs/heads/topic")

    selection.reconcile(rows: refreshed.rows)

    XCTAssertEqual(selection.selectedID, "refs/heads/alpha")
    XCTAssertEqual(selection.primaryRequest(rows: refreshed.rows)?.id, "git.switch_branch")
    XCTAssertEqual(
      selection.primaryRequest(rows: refreshed.rows)?.payload["full_ref_name"],
      .string("refs/heads/alpha")
    )
  }
}

private func pickerContext(
  branch: GitBranchSnapshot,
  branches: [GitBranchEntry]
) -> GitFocusedRepoContext {
  GitFocusedRepoContext(
    workspaceID: "workspace",
    workspaceTabID: "tab",
    sourcePaneContentID: "pane",
    sourcePaneTitle: "Terminal",
    sourcePaneIndex: 1,
    localCWD: "/repo",
    cwdSource: .shellReported,
    terminalProviderGeneration: 1,
    repositoryID: GitRepositoryID(root: "/repo"),
    repoRoot: "/repo",
    pathKind: .directory,
    snapshot: GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repo"),
      displayName: "repo",
      branch: branch,
      branches: branches,
      availability: GitRepositoryAvailability(state: .available)
    ),
    resolvedAt: Date(timeIntervalSince1970: 1),
    requestID: GitRequestID("picker"),
    contextGeneration: 7
  )
}

private func pickerBranch(
  _ fullRefName: String,
  _ displayName: String,
  _ kind: GitBranchKind,
  remote: String? = nil,
  upstreamFullRefName: String? = nil,
  upstreamDisplayName: String? = nil,
  current: Bool = false,
  worktree: String? = nil
) throws -> GitBranchEntry {
  GitBranchEntry(
    fullRefName: fullRefName,
    displayName: displayName,
    kind: kind,
    objectID: try GitObjectID(String(repeating: "a", count: 40)),
    remoteName: remote,
    upstreamFullRefName: upstreamFullRefName,
    upstreamDisplayName: upstreamDisplayName,
    isCurrent: current,
    checkedOutWorktreePath: worktree
  )
}
