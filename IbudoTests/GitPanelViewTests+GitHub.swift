@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

extension GitPanelViewTests {
  func testCheckoutProgressHasDistinctRunningAndCancellingFeedback() {
    for progress in [GitHubCheckoutProgress.running, .cancelling] {
      let model = GitPanelPullRequestModel(
        projection: .init(
          access: .ready, repositoryTargetID: "repo", createEligible: true,
          checkoutProgress: progress), isAttached: true)
      XCTAssertEqual(model.checkoutProgress, progress)
      XCTAssertEqual(
        model.operationMessage,
        progress == .running ? "Checking out pull request…" : "Cancelling checkout…")
      XCTAssertFalse(model.showsCreate)
    }
  }

  func testScopesMapToTheListRequestsAndFollowTheShownList() {
    func model(
      _ filter: GitHubPullRequestFilter = .open, currentBranch: Bool = false,
      supported: Bool = true
    ) -> GitPanelPullRequestModel {
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, repositoryTargetID: "repo", selectedFilter: filter,
          showsCurrentBranch: currentBranch, supportsCurrentBranchFilter: supported),
        isAttached: true)
    }
    XCTAssertEqual(model().offeredScopes, [.open, .currentBranch, .finished])
    XCTAssertEqual(model(supported: false).offeredScopes, [.open, .finished])
    XCTAssertEqual(
      model().offeredScopes.map { scope -> [ActionPayload?] in
        let payload = model().request(for: scope)?.payload
        return [payload?["filter"], payload?["current_branch"]]
      },
      [
        [.string("open"), .string("false")], [.string("all"), .string("true")],
        [.string("closed"), .string("false")],
      ])
    XCTAssertEqual(model().scope, .open)
    XCTAssertEqual(model(.all, currentBranch: true).scope, .currentBranch)
    XCTAssertEqual(model(.closed).scope, .finished)
    XCTAssertEqual(model(.all, currentBranch: true, supported: false).scope, .open)
  }

  func testOpenScopeCountsUpToTheListLimit() {
    func title(_ openCount: Int?) -> String {
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(access: .ready, openCount: openCount),
        isAttached: true
      ).title(of: .open)
    }
    XCTAssertEqual(title(nil), "Open")
    XCTAssertEqual(title(0), "Open (0)")
    XCTAssertEqual(title(29), "Open (29)")
    XCTAssertEqual(title(30), "Open (30+)")
  }

  func testCurrentBranchListsOpenPullRequestsFirst() throws {
    let rows = try [
      gitHubSummary(number: 1, title: "Merged", state: .merged),
      gitHubSummary(number: 2, title: "Open"),
      gitHubSummary(number: 3, title: "Closed", state: .closed),
      gitHubSummary(number: 4, title: "Also open"),
    ]
    func numbers(currentBranch: Bool) -> [Int] {
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, selectedFilter: .all, showsCurrentBranch: currentBranch,
          supportsCurrentBranchFilter: true, list: .accepted(rows)),
        isAttached: true
      ).rows.map(\.id.number)
    }
    XCTAssertEqual(numbers(currentBranch: true), [2, 4, 1, 3])
    XCTAssertEqual(numbers(currentBranch: false), [1, 2, 3, 4])
  }

  func testRowsNameOnlyABaseThatIsNotTheDefaultBranch() throws {
    let rows = try [
      gitHubSummary(number: 1, title: "To default", base: "dev"),
      gitHubSummary(number: 2, title: "Stacked"),
    ]
    func bases(defaultBranch: String?) -> [String?] {
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, defaultBaseRefName: defaultBranch, list: .accepted(rows)),
        isAttached: true
      ).rows.map(\.baseTitle)
    }
    XCTAssertEqual(bases(defaultBranch: "dev"), [nil, "main"])
    XCTAssertEqual(bases(defaultBranch: nil), ["dev", "main"])
  }

  func testRowAgeAndSpokenSummaryComeFromTheUpdateDate() throws {
    let updated = Date(timeIntervalSince1970: 1_000_000)
    let summary = try gitHubSummary(number: 1, title: "Aged", updatedAt: updated)
    func row(after seconds: TimeInterval) throws -> GitPanelPullRequestRow {
      try XCTUnwrap(
        GitPanelPullRequestModel(
          projection: GitPanelPullRequestsProjection(access: .ready, list: .accepted([summary])),
          isAttached: true, now: updated.addingTimeInterval(seconds)
        ).rows.first)
    }
    XCTAssertEqual(try row(after: 30).age, "now")
    XCTAssertEqual(try row(after: 3 * 3_600).age, "3h")
    XCTAssertTrue(
      try row(after: 0).spokenSummary.contains(
        updated.formatted(date: .long, time: .shortened)))
  }

  func testBarsShowChecksReviewAndMergeOfAnOpenPullRequest() throws {
    typealias Bar = GitPanelPullRequestBar
    func bars(
      _ counts: GitHubCheckCounts? = nil, decision: GitHubReviewDecision? = nil,
      reviews: [GitHubReviewOutcome] = [], blockers: [GitHubMergeBlocker]? = nil,
      draft: Bool = false
    ) throws -> [Bar] {
      Bar.bars(
        summary: try gitHubSummary(
          number: 1, title: "PR", draft: draft, reviewDecision: decision, reviews: reviews),
        checks: counts.map { GitHubCheckSummary(counts: $0) }, blockers: blockers)
    }

    XCTAssertEqual(
      try bars(),
      [
        Bar(tone: .idle, label: "Checks: not loaded yet"),
        Bar(tone: .idle, label: "Review: no approval yet"),
        Bar(tone: .idle, label: "Merge: not loaded yet"),
      ])
    let checkCases: [(GitHubCheckCounts, Bar)] = [
      (try .init(), Bar(tone: .idle, label: "Checks: none")),
      (try .init(pass: 4, skipping: 1), Bar(tone: .ok, label: "Checks: 4 passed, 1 skipped")),
      (try .init(skipping: 1), Bar(tone: .ok, label: "Checks: 1 skipped")),
      (try .init(pass: 3, pending: 1, unknown: 1), Bar(tone: .running, label: "Checks: 3 of 5 done")),
      (try .init(fail: 1, pending: 2, cancelled: 1), Bar(tone: .bad, label: "Checks: 1 failed, 1 cancelled")),
      (try .init(pass: 1, cancelled: 1), Bar(tone: .bad, label: "Checks: 1 cancelled")),
    ]
    for (counts, expected) in checkCases {
      XCTAssertEqual(try bars(counts)[0], expected)
    }
    XCTAssertEqual(
      try bars(decision: .approved, reviews: [.changesRequested])[1],
      Bar(tone: .ok, label: "Review: approved"))
    XCTAssertEqual(
      try bars(decision: .changesRequested)[1],
      Bar(tone: .bad, label: "Review: changes requested"))
    XCTAssertEqual(
      try bars(decision: .reviewRequired, reviews: [.approved])[1],
      Bar(tone: .idle, label: "Review: needs a review"))
    XCTAssertEqual(
      try bars(reviews: [.approved, .changesRequested])[1],
      Bar(tone: .bad, label: "Review: changes requested"))
    XCTAssertEqual(
      try bars(reviews: [.dismissed, .approved])[1], Bar(tone: .ok, label: "Review: approved"))
    XCTAssertEqual(
      try bars(blockers: [.conflicts])[2], Bar(tone: .bad, label: "Merge: conflicts"))
    XCTAssertEqual(
      try bars(blockers: [.behind])[2], Bar(tone: .idle, label: "Merge: waiting"))

    let ready = try bars(try .init(pass: 1), blockers: [])
    XCTAssertEqual(ready.map(\.tone), [.go, .go, .go])
    XCTAssertEqual(ready.map(\.label), ["Checks: 1 passed", "Review: no approval yet", "Merge: ready"])
    // Without a rule that asks for reviews, GitHub lets it merge anyway.
    XCTAssertEqual(
      try bars(try .init(pass: 1), reviews: [.changesRequested], blockers: []).map(\.tone),
      [.go, .bad, .go])
    let draft = try bars(try .init(fail: 1), blockers: [.draft, .conflicts], draft: true)
    XCTAssertEqual(draft.map(\.tone), [.draft, .draft, .draft])
    XCTAssertEqual(draft.map(\.label), ["Checks: 1 failed", "Review: draft", "Merge: draft"])
  }

  func testAFailedCheckCanBeOpenedAfterAFailedGitRefresh() throws {
    let model = GitPanelModel(
      state: .refreshFailed(context: context(snapshotBranch: "main"), reason: .refreshFailed))
    XCTAssertEqual(model.workspaceTabID, "tab-1")
  }

  func testFinishedRowsSayHowTheyEndedInsteadOfShowingBars() throws {
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, selectedFilter: .closed,
        list: .accepted([
          try gitHubSummary(number: 1, title: "Merged", state: .merged),
          try gitHubSummary(number: 2, title: "Closed", state: .closed),
        ])),
      isAttached: true)

    XCTAssertEqual(model.rows.map(\.bars), [[], []])
    XCTAssertEqual(model.rows.map(\.stateTitle), ["Merged", "Closed"])
  }

  func testPullRequestSyncIsUnavailableOnlyDuringActiveOwnership() throws {
    let repository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    func model(_ state: GitHubOperationState?) throws -> GitPanelPullRequestModel {
      let ownership = try state.map {
        try GitHubOperationOwnership(
          repositoryID: repository, operationID: "operation", kind: .close, state: $0)
      }
      return GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, repositoryTargetID: "repo",
          operationOwnership: ownership),
        isAttached: true)
    }

    XCTAssertNotNil(try model(nil).syncRequest)
    XCTAssertNil(try model(.active).syncRequest)
    XCTAssertNil(try model(.persistingUnresolved).syncRequest)
    XCTAssertNotNil(try model(.unresolved).syncRequest)
  }

  func testPullRequestProjectionKeepsCurrentAndFilteredRowsDistinctAndOpaque() throws {
    let current = try gitHubSummary(number: 7, title: "Current feature")
    let other = try gitHubSummary(number: 8, title: "Another change", checks: .failing)
    let projection = GitPanelPullRequestsProjection(
      access: .ready,
      repositoryTargetID: "repository-target",
      currentTargetID: "current-target",
      rowTargetIDs: [other.id: "row-target"],
      defaultBaseRefName: "main",
      selectedFilter: .open,
      current: .accepted(current),
      list: .accepted([current, other]),
      checks: [
        current.id: try GitHubCheckSummary(counts: GitHubCheckCounts()),
        other.id: try GitHubCheckSummary(counts: GitHubCheckCounts(pass: 1, fail: 2)),
      ]
    )
    let model = GitPanelPullRequestModel(projection: projection, isAttached: true)

    XCTAssertEqual(model.current?.title, "Current feature")
    XCTAssertEqual(model.rows.map(\.title), ["Current feature", "Another change"])
    XCTAssertEqual(model.rows.last?.bars.first?.label, "Checks: 2 failed")
    XCTAssertEqual(
      model.request(for: try XCTUnwrap(model.current), actionID: "github.open_pull_request"),
      ActionRequest(
        id: "github.open_pull_request",
        payload: ["target_id": .string("current-target")]
      )
    )
    XCTAssertEqual(
      model.request(for: try XCTUnwrap(model.rows.last), actionID: "github.close_pull_request"),
      ActionRequest(
        id: "github.close_pull_request",
        payload: ["target_id": .string("row-target")]
      )
    )
    XCTAssertEqual(
      model.filterRequest(.closed),
      ActionRequest(
        id: "github.select_pull_request_list",
        payload: [
          "target_id": .string("repository-target"),
          "filter": .string("closed"),
          "current_branch": .string("false"),
        ]))
  }

  func testPullRequestProjectionKeepsEveryCheckStateAndCapsRowsAtThirty() throws {
    let states: [GitHubCheckOverallStatus] = [
      .noChecks, .unknown, .cancelled, .skipping, .pending, .failing, .passing,
    ]
    let rows = try (1...35).map { index in
      try gitHubSummary(number: index, title: "PR \(index)", checks: states[(index - 1) % 7])
    }
    var checks: [GitHubPullRequestID: GitHubCheckSummary] = [:]
    for (row, state) in zip(rows, (0..<35).map({ states[$0 % 7] })) {
      checks[row.id] = try gitHubChecks(state)
    }
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", currentTargetID: nil,
        rowTargetIDs: Dictionary(
          uniqueKeysWithValues: rows.map { ($0.id, "target-\($0.id.number)") }),
        defaultBaseRefName: "main", selectedFilter: .open,
        current: .accepted(nil), list: .accepted(rows), checks: checks),
      isAttached: true)

    XCTAssertEqual(model.rows.count, 30)
    XCTAssertEqual(
      Array(model.rows.prefix(7)).map { $0.bars.first?.tone },
      [.idle, .running, .bad, .ok, .running, .bad, .ok])
    XCTAssertTrue(model.showsCreate)
    XCTAssertEqual(
      model.createRequest,
      ActionRequest(
        id: "github.open_create_pull_request_modal",
        payload: ["target_id": .string("repo")]))
  }

  func testDeletedForkRowsRemainVisibleButHeadDependentActionsAreDisabled() throws {
    let deleted = try gitHubSummary(
      number: 9, title: "Merged fork", state: .merged, headRepositoryAvailable: false)
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", currentTargetID: nil,
        rowTargetIDs: [deleted.id: "deleted-target"], defaultBaseRefName: "main",
        selectedFilter: .merged, current: .accepted(nil), list: .accepted([deleted])),
      isAttached: true)
    let row = try XCTUnwrap(model.rows.first)

    XCTAssertEqual(row.branchTitle, "feature")
    XCTAssertEqual(row.actionIDs, ["github.open_pull_request"])
    XCTAssertEqual(row.unavailableReason, "The head repository is no longer available.")
  }

  func testPullRequestContextMenusExposeOnlyStateValidActionsAndStableIdentifiers() throws {
    let current = try gitHubSummary(number: 1, title: "Current")
    let open = try gitHubSummary(number: 2, title: "Open")
    let draft = try gitHubSummary(number: 3, title: "Draft", draft: true)
    let closed = try gitHubSummary(number: 4, title: "Closed", state: .closed)
    let merged = try gitHubSummary(number: 5, title: "Merged", state: .merged)
    let deleted = try gitHubSummary(
      number: 6, title: "Deleted fork", headRepositoryAvailable: false)
    let rows = [current, open, draft, closed, merged, deleted]
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", currentTargetID: "current",
        rowTargetIDs: Dictionary(
          uniqueKeysWithValues: rows.map {
            ($0.id, "row-\($0.id.number)")
          }), current: .accepted(current), list: .accepted(rows)),
      isAttached: true)

    let currentRow = try XCTUnwrap(model.current)
    XCTAssertEqual(
      currentRow.contextActionIDs,
      ["github.close_pull_request", "github.open_merge_pull_request_modal"])
    XCTAssertEqual(
      currentRow.accessibilityIdentifier(for: "github.close_pull_request"),
      "github-current-pull-request-close")
    XCTAssertEqual(
      currentRow.accessibilityIdentifier(for: "github.open_pull_request"),
      "github-current-pull-request-open")

    let projected = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.id.number, $0) })
    XCTAssertEqual(
      projected[1]?.contextActionIDs,
      ["github.close_pull_request", "github.open_merge_pull_request_modal"])
    XCTAssertEqual(
      projected[2]?.contextActionIDs,
      [
        "github.checkout_pull_request", "github.close_pull_request",
        "github.open_merge_pull_request_modal",
      ])
    XCTAssertEqual(
      projected[3]?.contextActionIDs,
      ["github.checkout_pull_request", "github.close_pull_request"])
    XCTAssertEqual(projected[4]?.contextActionIDs, [])
    XCTAssertEqual(projected[5]?.contextActionIDs, [])
    XCTAssertEqual(projected[6]?.contextActionIDs, ["github.close_pull_request"])
    XCTAssertEqual(
      projected[2]?.accessibilityIdentifier(for: "github.checkout_pull_request"),
      "github-pull-request-row-2-checkout")
  }

  func testPullRequestContextMenuItemsKeepOperationsBeforeURLCommands() throws {
    let open = try gitHubSummary(number: 7, title: "Open")
    let closed = try gitHubSummary(number: 8, title: "Closed", state: .closed)
    let merged = try gitHubSummary(number: 9, title: "Merged", state: .merged)
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready,
        rowTargetIDs: [
          open.id: "open-target", closed.id: "closed-target", merged.id: "merged-target",
        ],
        list: .accepted([open, closed, merged])),
      isAttached: true)
    let rows = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.id.number, $0) })

    XCTAssertEqual(
      rows[7]?.contextMenuItems.map(\.id),
      [
        .checkout, .close, .merge, .openInBrowserPane, .openInDefaultBrowser, .copyURL,
      ])
    XCTAssertEqual(
      rows[8]?.contextMenuItems.map(\.id),
      [.openInBrowserPane, .openInDefaultBrowser, .copyURL])
    XCTAssertEqual(
      rows[9]?.contextMenuItems.map(\.id),
      [.openInBrowserPane, .openInDefaultBrowser, .copyURL])
  }

  func testPullRequestURLContextCommandsBuildRequestsAndDistinctIdentifiers() throws {
    let closed = try gitHubSummary(number: 7, title: "Closed", state: .closed)
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, rowTargetIDs: [closed.id: "closed-target"],
        list: .accepted([closed])),
      isAttached: true)
    let row = try XCTUnwrap(model.rows.first)

    XCTAssertEqual(
      model.request(for: row, menuItemID: .openInBrowserPane),
      ActionRequest(
        id: "github.open_pull_request",
        payload: [
          "target_id": .string("closed-target"),
          "destination": .string("embedded_browser"),
        ]))
    XCTAssertEqual(
      model.request(for: row, menuItemID: .openInDefaultBrowser),
      ActionRequest(
        id: "github.open_pull_request",
        payload: [
          "target_id": .string("closed-target"),
          "destination": .string("system_browser"),
        ]))
    XCTAssertEqual(
      model.request(for: row, menuItemID: .copyURL),
      ActionRequest(
        id: "github.copy_pull_request_url",
        payload: ["target_id": .string("closed-target")]))
    XCTAssertEqual(
      model.request(for: row, actionID: "github.open_pull_request"),
      ActionRequest(
        id: "github.open_pull_request",
        payload: ["target_id": .string("closed-target")]))
    XCTAssertEqual(
      row.contextMenuItems.map { row.accessibilityIdentifier(for: $0.id) },
      [
        "github-pull-request-row-7-open-browser-pane",
        "github-pull-request-row-7-open-default-browser",
        "github-pull-request-row-7-copy-url",
      ])
  }

  func testPullRequestStatesDoNotCollapseFailuresIntoEmptyResults() {
    let cases: [(GitPanelPullRequestAccess, String)] = [
      (.loading, "Loading pull requests…"),
      (.executableMissing, "GitHub CLI was not found in the repository environment."),
      (.repositoryUnresolved, "GitHub repository could not be resolved."),
      (.unreachable, "Could not reach GitHub. Sync to retry."),
      (.requestFailed, "GitHub could not complete the request. Sync to retry."),
      (.repositoryAmbiguous, "Choose a default repository with gh repo set-default."),
      (.authenticationRequired, "GitHub authentication is required."),
      (.remoteUnavailable, "Can't reach this repository's Git session. Reconnect to load pull requests."),
    ]
    for (access, expected) in cases {
      let model = GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(access: access), isAttached: true)
      XCTAssertEqual(model.statusMessage, expected)
      XCTAssertNil(model.listMessage)
      XCTAssertFalse(model.showsCreate)
    }
    let failed = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, selectedFilter: .open, current: .failed,
        list: .failed), isAttached: true)
    XCTAssertEqual(failed.currentMessage, "Current pull request refresh failed.")
    XCTAssertEqual(failed.listMessage, "Pull request refresh failed.")

  }

  func testPullRequestRefreshUsesTheIconInsteadOfAStaleOrRefreshingMessage() throws {
    let summary = try gitHubSummary(number: 12, title: "Retained")

    let refreshing = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, list: .loading([summary])), isAttached: true)
    XCTAssertNil(refreshing.listMessage)
    XCTAssertTrue(refreshing.isRefreshing)

    let stale = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, list: .stale([summary])), isAttached: true)
    XCTAssertNil(stale.listMessage)
    XCTAssertFalse(stale.isRefreshing)

    let initial = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, list: .loading(nil)), isAttached: true)
    XCTAssertEqual(initial.listMessage, "Loading pull requests…")
    XCTAssertTrue(initial.isRefreshing)
  }

  func testPullRequestsLoadOnOpenOnlyWhenLoadingCanSucceed() {
    func model(
      _ access: GitPanelPullRequestAccess, hasNoRemotes: Bool = false
    ) -> GitPanelPullRequestModel {
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: access, repositoryTargetID: "repo", selectedFilter: .merged),
        isAttached: true, hasNoRemotes: hasNoRemotes)
    }
    let loadable: [GitPanelPullRequestAccess] = [
      .notLoaded, .ready, .environmentUnavailable, .unreachable, .requestFailed,
    ]
    for access in loadable {
      let current = model(access)
      XCTAssertEqual(current.loadOnOpenRequest, current.filterRequest(.merged))
    }
    let unloadable: [GitPanelPullRequestAccess] = [
      .authenticationRequired, .remoteUnavailable, .repositoryUnresolved, .loading,
    ]
    for access in unloadable {
      XCTAssertNil(model(access).loadOnOpenRequest)
    }
    XCTAssertNil(model(.notLoaded, hasNoRemotes: true).loadOnOpenRequest)
  }

  func testPullRequestsLoadOnOpenFallsBackToOpenWithoutUpstream() {
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", selectedFilter: .all,
        showsCurrentBranch: true, supportsCurrentBranchFilter: false),
      isAttached: true)

    XCTAssertNotNil(model.loadOnOpenRequest)
    XCTAssertEqual(model.loadOnOpenRequest, model.request(for: .open))
  }

  func testPullRequestChecksPollOnlyWhileSomeCheckCanStillChange() throws {
    func model(
      unsettled: Bool, access: GitPanelPullRequestAccess = .ready
    ) throws -> GitPanelPullRequestModel {
      let rows = try (1...2).map { try gitHubSummary(number: $0, title: "PR") }
      return GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: access, repositoryTargetID: "repo", selectedFilter: .open,
          list: .accepted(rows), unsettledIDs: unsettled ? [rows[1].id] : []),
        isAttached: true)
    }
    let poll = try XCTUnwrap(model(unsettled: true).pollChecksRequest)
    XCTAssertEqual(poll.id, "github.select_pull_request_list")
    XCTAssertEqual(
      poll.payload,
      [
        "target_id": .string("repo"), "filter": .string("open"),
        "current_branch": .string("false"), "only_unsettled": .string("true"),
      ])
    XCTAssertNil(try model(unsettled: false).pollChecksRequest)
    XCTAssertNil(try model(unsettled: true, access: .remoteUnavailable).pollChecksRequest)

    let current = try gitHubSummary(number: 3, title: "Not in the list")
    XCTAssertNil(
      GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, repositoryTargetID: "repo", selectedFilter: .closed,
          current: .accepted(current), list: .accepted([]), unsettledIDs: [current.id]),
        isAttached: true
      ).pollChecksRequest)
  }

  func testOnlyAReplacedTargetSkipsReadingTheShownListAgain() throws {
    func look(
      _ target: String?, root: String = "/repo", filter: GitHubPullRequestFilter = .open
    ) -> GitPanelPullRequestLook {
      let model = GitPanelPullRequestModel(
        projection: GitPanelPullRequestsProjection(
          access: .ready, repositoryTargetID: target, selectedFilter: filter),
        isAttached: true)
      return GitPanelPullRequestLook(
        repositoryID: GitRepositoryID(serverCanonicalRoot: root), request: model.loadOnOpenRequest)
    }
    let shown = look("new")

    XCTAssertEqual(
      shown.request(after: look("old"), sinceLastLook: 60)?.payload["only_unsettled"],
      .string("true"))
    // The look just before the replacement may have been refused, so it is repeated.
    XCTAssertEqual(shown.request(after: look("old"), sinceLastLook: 1), shown.request)
    for previous in [shown, look(nil), look("old", root: "/other"), look("old", filter: .closed)] {
      XCTAssertEqual(shown.request(after: previous, sinceLastLook: 60), shown.request)
    }
    XCTAssertNotNil(shown.request)
    XCTAssertNil(look(nil).request(after: shown, sinceLastLook: 60))
  }

  func testUnreachableRepositoryKeepsItsRowsAndChecks() throws {
    let summary = try gitHubSummary(number: 12, title: "Held")
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .remoteUnavailable, repositoryTargetID: "repo", list: .stale([summary]),
        checks: [summary.id: try gitHubChecks(.failing)]),
      isAttached: true)

    XCTAssertEqual(model.rows.map(\.title), ["Held"])
    XCTAssertEqual(model.rows.first?.bars.first?.label, "Checks: 1 failed")
    XCTAssertNotNil(model.statusMessage)
    XCTAssertFalse(model.showsCreate)
  }

  func testPullRequestRefreshRetainsEmptyState() {
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, list: .loading([])), isAttached: true)

    XCTAssertEqual(model.listMessage, "No pull requests.")
    XCTAssertTrue(model.isRefreshing)
  }

  func testStaleAuthorityKeepsStateValidRowActionsAndHeldChecks() throws {
    let summary = try gitHubSummary(number: 12, title: "Retained", checks: .passing)
    let checks = try gitHubChecks(.passing)
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", currentTargetID: "current",
        rowTargetIDs: [summary.id: "row"], selectedFilter: .open,
        current: .stale(summary), list: .failedRetaining([summary]),
        checks: [summary.id: checks]),
      isAttached: true)

    XCTAssertEqual(model.currentMessage, "Showing cached current pull request data.")
    XCTAssertEqual(model.listMessage, "Pull request refresh failed. Showing retained data.")
    XCTAssertEqual(model.current?.bars.first?.label, "Checks: 1 passed")
    XCTAssertEqual(
      model.current?.actionIDs,
      [
        "github.open_pull_request", "github.close_pull_request",
        "github.open_merge_pull_request_modal",
      ])
    XCTAssertEqual(
      model.rows.first?.actionIDs,
      [
        "github.open_pull_request", "github.close_pull_request",
        "github.open_merge_pull_request_modal",
      ])
  }

  func testDetachedBranchNeverOffersCreate() {
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", selectedFilter: .open,
        current: .accepted(nil), list: .accepted([])), isAttached: false)

    XCTAssertEqual(model.currentMessage, "Detached HEAD. Create Pull Request is unavailable.")
    XCTAssertFalse(model.showsCreate)
  }

  func testIneligibleProjectionDoesNotOfferCreate() {
    let model = GitPanelPullRequestModel(
      projection: GitPanelPullRequestsProjection(
        access: .ready, repositoryTargetID: "repo", selectedFilter: .open,
        current: .accepted(nil), list: .accepted([]), createEligible: false),
      isAttached: true)

    XCTAssertFalse(model.showsCreate)
    XCTAssertNil(model.createRequest)
  }

  func testRefusedCreateDispatchHasAnInlineReason() {
    let reason = "GitHub actions are unavailable while ibùdó is terminating."
    XCTAssertEqual(
      GitPanelPullRequestModel.createFailureMessage(
        .unavailable(ActionUnavailable(reason: reason, diagnosticCode: "github_terminating"))),
      reason)
    XCTAssertNil(
      GitPanelPullRequestModel.createFailureMessage(
        .succeeded(ActionDispatchReceipt(actionID: "github.open_create_pull_request_modal"))))
  }
}

extension GitPanelViewTests {
  fileprivate func gitHubSummary(
    number: Int, title: String, state: GitHubPullRequestState = .open,
    checks: GitHubCheckOverallStatus = .noChecks,
    headRepositoryAvailable: Bool = true, draft: Bool = false,
    mergeability: GitHubPullRequestMergeability = .mergeable, base: String = "main",
    reviewDecision: GitHubReviewDecision? = nil, reviews: [GitHubReviewOutcome] = [],
    updatedAt: Date? = nil
  ) throws -> GitHubPullRequestSummary {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    return try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: title,
      state: state, isDraft: draft, baseRefName: base, headRefName: "feature",
      headObjectID: GitObjectID("0123456789012345678901234567890123456789"),
      headRepositoryID: headRepositoryAvailable ? repository : nil,
      crossRepository: headRepositoryAvailable ? .no : .unknown,
      mergeability: mergeability, reviewDecision: reviewDecision,
      reviews: reviews.map { GitHubReview(author: nil, outcome: $0) },
      url: URL(string: "https://github.com/acme/widgets/pull/\(number)")!,
      updatedAt: updatedAt ?? Date(timeIntervalSince1970: TimeInterval(number)))
  }

  fileprivate func gitHubChecks(_ state: GitHubCheckOverallStatus) throws -> GitHubCheckSummary {
    let counts: GitHubCheckCounts
    switch state {
    case .noChecks: counts = try GitHubCheckCounts()
    case .passing: counts = try GitHubCheckCounts(pass: 1)
    case .failing: counts = try GitHubCheckCounts(fail: 1)
    case .pending: counts = try GitHubCheckCounts(pending: 1)
    case .unknown: counts = try GitHubCheckCounts(unknown: 1)
    case .cancelled: counts = try GitHubCheckCounts(cancelled: 1)
    case .skipping: counts = try GitHubCheckCounts(skipping: 1)
    }
    return GitHubCheckSummary(counts: counts)
  }
}
