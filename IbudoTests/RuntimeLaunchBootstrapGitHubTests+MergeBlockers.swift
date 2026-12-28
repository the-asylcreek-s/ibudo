import AppKit
import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
@testable import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapGitHubTests {
  func testMergeSheetShowsWhyItCannotMergeAndRefreshesWhenGitHubChanges() async throws {
    let runner = GitHubMergeBlockersRunner()
    try await withOpenMergeSheet(runner: runner, reviewDecision: .reviewRequired) { sheet in
      let state = sheet.state
      let production = sheet.production
      XCTAssertEqual(state.presentation.blockers, [.reviewRequired])
      XCTAssertFalse(state.canSubmit)

      // GitHub can call the merge state clean before the pull request itself reads mergeable, and
      // the server merges only a mergeable one.
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", mergeable: "UNKNOWN")
      state.refreshRequested = true
      try await waitForMergeSheet(production) {
        $0.presentation.blockers == [.checkingMergeability] && !$0.isRefreshing
      }
      XCTAssertFalse(state.canSubmit)

      // The user picks a method, then GitHub settles and the list behind the sheet reads it first.
      state.selectedMethod = .squash
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
      try await acceptList(
        [mergeSheetPullRequest(.approved)], in: sheet.runtime, prepared: sheet.prepared,
        query: sheet.listQuery)
      state.refreshRequested = true
      try await waitForMergeSheet(production) { $0.presentation.blockers.isEmpty && $0.canSubmit }
      XCTAssertEqual(state.selectedMethod, .squash)
      XCTAssertFalse(state.isRefreshing)

      // The click refuses another title than the one the sheet loaded, so a ready sheet follows
      // what the list reads behind it.
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", title: "Renamed")
      try await acceptList(
        [mergeSheetPullRequest(.approved, title: "Renamed")], in: sheet.runtime,
        prepared: sheet.prepared, query: sheet.listQuery)
      try await waitForMergeSheet(production) {
        $0.presentation.targetTitle.contains("Renamed") && $0.canSubmit
      }

      // A push between the two reads leaves checks about the commit before it.
      await runner.setCheckedHead(String(repeating: "c", count: 40))
      state.refreshRequested = true
      try await waitForMergeSheet(production) {
        $0.presentation.blockers == [.checkingMergeability] && !$0.canSubmit
      }
    }
  }

  func testRefusedMergeCanBeTriedAgainFromTheSameSheet() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      let state = sheet.state
      let production = sheet.production
      state.selectedMethod = .squash

      // Still mergeable, but not the pull request the sheet showed.
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", title: "Renamed")
      production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(production) {
        $0.presentation.targetTitle.contains("Renamed") && $0.canSubmit
      }
      XCTAssertFalse(state.isTerminal)
      XCTAssertEqual(state.feedback, "This sheet was out of date, so nothing was merged. Try again.")
      XCTAssertEqual(state.selectedMethod, .squash)

      // No longer mergeable: the sheet says why, then becomes ready when that clears.
      await runner.setFacts(
        mergeState: "BLOCKED", reviewDecision: "CHANGES_REQUESTED", title: "Renamed")
      production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(production) { $0.presentation.blockers == [.changesRequested] }
      XCTAssertNil(state.feedback)
      XCTAssertFalse(state.isTerminal)
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", title: "Renamed")
      state.refreshRequested = true
      try await waitForMergeSheet(production) { $0.canSubmit }

      // A second click must not reach GitHub with the facts that were just refused.
      state.refreshRequested = true
      XCTAssertFalse(state.canSubmit)
      try await waitForMergeSheet(production) { $0.canSubmit }

      let mergesBefore = await runner.mergeCount
      XCTAssertEqual(mergesBefore, 0)
      production.modalCoordinator.submitForTesting()
      try await waitForMergeSheetToClose(sheet)
      let mergesAfter = await runner.mergeCount
      XCTAssertEqual(mergesAfter, 1)
    }
  }

  func testHarmlessChangesDoNotStopTheMerge() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "REVIEW_REQUIRED")
    try await withOpenMergeSheet(runner: runner, reviewDecision: .reviewRequired) { sheet in
      // A check passes, someone approves and someone comments while the sheet is open.
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
      await runner.setCheckAndComment("SUCCESS")
      sheet.production.modalCoordinator.submitForTesting()
      try await waitForMergeSheetToClose(sheet)
      let merges = await runner.mergeCount
      XCTAssertEqual(merges, 1)
    }
  }

  func testMergeGoesAheadRightAfterTheListReadAComment() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      await runner.setCheckAndComment("SUCCESS")
      try await acceptList(
        [mergeSheetPullRequest(.approved, updatedAt: "2026-08-02T00:00:00Z")], in: sheet.runtime,
        prepared: sheet.prepared, query: sheet.listQuery)
      // Clicks before the sheet has followed the list.
      sheet.production.modalCoordinator.mergeFormValues[sheet.formID] = .init(
        method: .squash, deleteLocalHead: false, deleteRemoteHead: false, switchTarget: nil)
      let result = await sheet.runtime.gitHubWorkflowCoordinator.mergePullRequest(
        targetID: sheet.targetID, formID: sheet.formID, confirmation: .none)
      XCTAssertEqual(
        result, .succeeded(ActionDispatchReceipt(actionID: "github.merge_pull_request")))
      let merges = await runner.mergeCount
      XCTAssertEqual(merges, 1)
    }
  }

  func testQueuedMergeStopsForANewFailureAndAConflict() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.requireMergeQueue()
    try await withOpenMergeSheet(runner: runner) { sheet in
      XCTAssertTrue(sheet.state.canSubmit, "a queue waits for reviews and checks itself")

      await runner.setCheckAndComment("FAILURE")
      sheet.production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(sheet.production) { $0.feedback != nil && $0.canSubmit }
      XCTAssertEqual(
        sheet.state.feedback, "This sheet was out of date, so nothing was merged. Try again.")

      await runner.setFacts(
        mergeState: "DIRTY", reviewDecision: "REVIEW_REQUIRED", mergeable: "CONFLICTING")
      sheet.state.refreshRequested = true
      try await waitForMergeSheet(sheet.production) { $0.presentation.blockers == [.conflicts] }
      XCTAssertFalse(sheet.state.canSubmit)
      let merges = await runner.mergeCount
      XCTAssertEqual(merges, 0)
    }
  }

  func testRefusedMergeSaysWhenThePullRequestWasMergedElsewhere() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      let state = sheet.state
      let production = sheet.production
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", state: "MERGED")
      production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(production) { $0.feedback == "Pull request is merged." }
      XCTAssertTrue(state.isTerminal)
    }
  }

  func testOpenMergeSheetSaysWhenThePullRequestWasMergedAndLeftTheList() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", state: "MERGED")
      try await acceptList(
        [], in: sheet.runtime, prepared: sheet.prepared, query: sheet.listQuery)
      sheet.state.refreshRequested = true
      try await waitForMergeSheet(sheet.production) { $0.feedback == "Pull request is merged." }
      XCTAssertTrue(sheet.state.isTerminal)
    }
  }

  func testTemporaryRefusalsLeaveTheMergeSheetUsable() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      let workflow = sheet.runtime.gitHubWorkflowCoordinator
      let repositoryID = sheet.prepared.context.repositoryID
      workflow.checkoutProgress[repositoryID] = .running
      sheet.production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(sheet.production) {
        $0.feedback == "A pull request checkout is already running." && $0.canSubmit
      }
      workflow.checkoutProgress[repositoryID] = nil

      // The read after the refusal fails too, and Merge comes back all the same.
      await runner.setReachable(false)
      sheet.production.modalCoordinator.submitForTesting()
      try await waitForMergeSheet(sheet.production) {
        $0.feedback?.hasPrefix("Could not read the latest state from GitHub") == true
          && $0.canSubmit
      }
      XCTAssertFalse(sheet.state.isTerminal)
    }
  }

  /// The command palette opens the sheet for the branch's own pull request, not for a list row.
  func testMergeFromTheCurrentBranchOutlivesAFailedRead() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner, fromCurrentBranch: true) { sheet in
      await runner.setReachable(false)
      let isRead = await sheet.runtime.gitHubRepositoryStore.syncCurrentAndList(
        binding: sheet.prepared.binding, currentQuery: sheet.prepared.query)
      XCTAssertFalse(isRead)
      await sheet.runtime.gitHubWorkflowCoordinator.reproject(targetID: sheet.prepared.targetID)

      await runner.setReachable(true)
      sheet.production.modalCoordinator.submitForTesting()
      try await waitForMergeSheetToClose(sheet)
      let merges = await runner.mergeCount
      XCTAssertEqual(merges, 1)
    }
  }

  func testMergeWithAnUnknownOutcomeCannotBeSentAgain() async throws {
    for reply in [
      GitHubHTTPResult(outcome: .uncertain, failure: .transport), .init(statusCode: 502),
    ] {
      let runner = GitHubMergeBlockersRunner()
      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
      try await withOpenMergeSheet(runner: runner) { sheet in
        await runner.setMergeReply(reply)
        sheet.production.modalCoordinator.submitForTesting()
        try await waitForMergeSheet(sheet.production) { $0.feedback != nil && !$0.isPending }

        // Coming back to the app must not replace the reason the sheet is locked.
        sheet.state.refreshRequested = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(sheet.state.refreshRequested, "a locked sheet is not read again")
        XCTAssertEqual(
          sheet.state.feedback,
          "The pull request merge outcome is unresolved. "
            + "Close this dialog and Sync before trying again.")
        XCTAssertTrue(sheet.state.isTerminal)
        sheet.production.modalCoordinator.submitForTesting()
        let merges = await runner.mergeCount
        XCTAssertEqual(merges, 1)
      }
    }
  }

  /// Only another click settles a merge whose receipt was lost, even once GitHub shows it merged.
  func testMergeWaitingForItsReceiptStaysRetryableOnceItIsMerged() async throws {
    let runner = GitHubMergeBlockersRunner()
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    try await withOpenMergeSheet(runner: runner) { sheet in
      let workflow = sheet.runtime.gitHubWorkflowCoordinator
      let session = try XCTUnwrap(sheet.production.mergeSessions[sheet.formID])
      let target = try XCTUnwrap(workflow.targets[sheet.targetID])
      let authority = try XCTUnwrap(
        workflow.validatedAuthority(for: "github.merge_pull_request", target: target))
      let binding = try GitHubMergeConfirmationBinding(
        presentation: session.presentation,
        checks: GitHubCheckSummary(counts: GitHubCheckCounts()),
        authorization: GitHubMergeAuthorizationBinding(
          authority: session.authority, selectedMethod: .squash),
        consequence: .immediate, cleanup: GitHubMergeCleanupProgress(requested: [], completed: []),
        cleanupBindings: nil)
      sheet.production.mergeSessions[sheet.formID]?.ownerRetry = (authority, binding)

      await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", state: "MERGED")
      sheet.state.refreshRequested = true
      try await waitForMergeSheet(sheet.production) { !$0.refreshRequested && !$0.isRefreshing }

      XCTAssertFalse(sheet.state.isTerminal)
      XCTAssertTrue(sheet.state.canSubmit)
    }
  }

  /// The branch can get another pull request while the sheet for its first one is open.
  func testMergeSheetStaysOnThePullRequestItOpenedFor() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let executor = GitHubMergePresentationCapture()
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory,
      runner: GitHubMergeBlockersRunner(), localBinding: try await Self.verifiedGitHubCacheOwner(),
      executorFactory: { _, _ in executor })
    await runtime.reconcileGitFocusedRepoRuntime()
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let opened = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: try resolvedContext(in: runtime), repositoryID: repositoryID,
      current: opened)
    let coordinator = runtime.gitHubWorkflowCoordinator
    let targetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.currentPullRequestTargetID)
    let result = await coordinator.openMergePullRequest(targetID: targetID)
    XCTAssertEqual(result, .succeeded)
    let invocation = try XCTUnwrap(executor.invocation)

    let store = runtime.gitHubRepositoryStore
    let token = await store.beginCurrentRead(binding: prepared.binding, query: prepared.query)
    let accepted = await store.acceptCurrent(
      try Self.pullRequest(repositoryID: repositoryID, number: 13), for: try XCTUnwrap(token),
      source: .runtime)
    XCTAssertTrue(accepted)
    await coordinator.reproject(targetID: prepared.targetID)
    let refreshed = await invocation.prepare()

    XCTAssertNil(refreshed)
    XCTAssertEqual(coordinator.targets[targetID]?.pullRequest?.id, opened.id)
  }

  private struct OpenMergeSheet {
    let runtime: IbudoRuntime
    let production: GitHubProductionWorkflowCoordinator
    let state: GitHubMergePullRequestFormState
    let prepared: GitHubPreparedAuthority
    let listQuery: GitHubPullRequestListQuery
    let targetID: String
    let formID: String
  }

  /// Opens the merge sheet for pull request 12, from its list row unless told otherwise, and
  /// shuts down afterwards.
  private func withOpenMergeSheet(
    runner: GitHubMergeBlockersRunner, reviewDecision: GitHubReviewDecision = .approved,
    fromCurrentBranch: Bool = false,
    _ body: (OpenMergeSheet) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    GitHubProductionWorkflowCoordinator.mergeRefreshTimingForTesting = .init(
      tick: .milliseconds(5), waiting: .seconds(60), blocked: .seconds(60))
    defer { GitHubProductionWorkflowCoordinator.mergeRefreshTimingForTesting = nil }
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner,
      localBinding: try await Self.verifiedGitHubCacheOwner())
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let actionContext = Self.actionContext(context)
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled],
      backing: .buffered, defer: false)
    originWindow.isReleasedWhenClosed = false
    originWindow.makeKeyAndOrderFront(nil)
    AppShellRouteContextProvider.registerActionContext(for: originWindow) { actionContext }
    defer { originWindow.close() }
    let summary = try mergeSheetPullRequest(reviewDecision)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: summary.id.repositoryID, current: summary)
    let repository = await runtime.gitHubRepositoryStore.model(for: prepared.context.repositoryID)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: summary.id.repositoryID, selection: XCTUnwrap(repository?.selectedList),
      generation: prepared.context.contextGeneration)
    let production = runtime.gitHubProductionWorkflowCoordinator
    try await acceptList([summary], in: runtime, prepared: prepared, query: listQuery)
    let projection = runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
      .gitHubProjection
    let targetID = try XCTUnwrap(
      fromCurrentBranch
        ? projection?.currentPullRequestTargetID : projection?.pullRequestTargetIDs[summary.id])

    let result = await runtime.gitHubWorkflowCoordinator.openMergePullRequest(
      targetID: targetID, context: actionContext)
    XCTAssertEqual(result, .succeeded)
    try await waitForMergeSheet(production) { !$0.isLoading }
    try await body(
      OpenMergeSheet(
        runtime: runtime, production: production,
        state: XCTUnwrap(production.modalCoordinator.mergeStateForTesting),
        prepared: prepared, listQuery: listQuery,
        targetID: targetID, formID: XCTUnwrap(production.mergeSessions.keys.first)))

    let shouldTerminate = await runtime.applicationWillTerminate().value
    XCTAssertTrue(shouldTerminate)
    for task in production.presentationTasks.values { await task.value }
  }

  private func mergeSheetPullRequest(
    _ decision: GitHubReviewDecision, title: String = "Pull request",
    updatedAt: String = "2026-08-01T00:00:00Z"
  ) throws -> GitHubPullRequestSummary {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    return try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repositoryID, number: 12),
      title: title, state: .open, isDraft: false,
      baseRefName: "main", headRefName: "feature",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repositoryID, crossRepository: .no,
      mergeability: .mergeable, reviewDecision: decision,
      url: URL(string: "https://github.com/owner/repository/pull/12")!,
      updatedAt: XCTUnwrap(ISO8601DateFormatter().date(from: updatedAt)))
  }

  /// The list behind the sheet reads GitHub.
  private func acceptList(
    _ rows: [GitHubPullRequestSummary], in runtime: IbudoRuntime,
    prepared: GitHubPreparedAuthority, query: GitHubPullRequestListQuery
  ) async throws {
    let token = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: query)
    let accepted = await runtime.gitHubRepositoryStore.acceptList(
      rows, for: try XCTUnwrap(token), source: .runtime)
    XCTAssertTrue(accepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
  }

  private func waitForMergeSheetToClose(
    _ sheet: OpenMergeSheet, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let coordinator = sheet.production.modalCoordinator
    for _ in 0..<1_000 where coordinator.openMergeState(formID: sheet.formID) != nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(coordinator.openMergeState(formID: sheet.formID), file: file, line: line)
  }

  private func waitForMergeSheet(
    _ production: GitHubProductionWorkflowCoordinator,
    file: StaticString = #filePath, line: UInt = #line,
    until condition: (GitHubMergePullRequestFormState) -> Bool
  ) async throws {
    for _ in 0..<1_000 {
      if let state = production.modalCoordinator.mergeStateForTesting, condition(state) { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("merge sheet never reached the expected state", file: file, line: line)
    throw CancellationError()
  }
}

/// Serves one pull request whose merge facts the test can change while the sheet is open.
actor GitHubMergeBlockersRunner: GitHubHTTPExecuting {
  private var mergeState = "BLOCKED"
  private var reviewDecision = "REVIEW_REQUIRED"
  private var mergeable = "MERGEABLE"
  private var title = "Pull request"
  private var state = "OPEN"
  private var checkedHead = String(repeating: "a", count: 40)
  private var checks = "null"
  private var mergeQueue = "null"
  private var updatedAt = "2026-08-01T00:00:00Z"
  private var mergeReply: GitHubHTTPResult?
  private var isReachable = true
  private(set) var mergeCount = 0

  func setFacts(
    mergeState: String, reviewDecision: String, mergeable: String = "MERGEABLE",
    title: String = "Pull request", state: String = "OPEN"
  ) {
    self.title = title
    self.state = state
    self.mergeState = mergeState
    self.reviewDecision = reviewDecision
    self.mergeable = mergeable
  }

  func setCheckedHead(_ head: String) { checkedHead = head }

  func setCheckAndComment(_ checkState: String) {
    checks = """
      {"contexts":{"pageInfo":{"hasNextPage":false},"nodes":[
      {"__typename":"StatusContext","context":"tests","state":"\(checkState)"}]}}
      """
    updatedAt = "2026-08-02T00:00:00Z"
  }

  func requireMergeQueue() { mergeQueue = "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}" }

  /// Answers a merge with `reply` while the pull request still reads as open.
  func setMergeReply(_ reply: GitHubHTTPResult) { mergeReply = reply }

  func setReachable(_ isReachable: Bool) { self.isReachable = isReachable }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    if !isReachable { return .init(outcome: .notDispatched, failure: .transport) }
    let query = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
    if request.method == .get {
      return success(request.path.hasSuffix("/pulls/12") ? "{\"node_id\":\"PR_12\"}" : "[]")
    }
    if query.contains("mergePullRequest(input") || query.contains("enablePullRequestAutoMerge(input") {
      mergeCount += 1
      if let mergeReply {
        mergeable = "UNKNOWN"
        return mergeReply
      }
      state = "MERGED"
      return success("{\"data\":{\"mergePullRequest\":{\"pullRequest\":{\"id\":\"PR_12\"}}}}")
    }
    if query.contains("statusCheckRollup") {
      return success(
        GitHubHTTPTestPayload.emptyChecks.replacingOccurrences(of: "CLEAN", with: mergeState)
          .replacingOccurrences(of: String(repeating: "a", count: 40), with: checkedHead)
          .replacingOccurrences(
            of: "\"statusCheckRollup\":null", with: "\"statusCheckRollup\":\(checks)"))
    }
    if query.contains("pullRequests(first:30") {
      let rows = state == "OPEN" || !query.contains("\"states\":[\"OPEN\"]") ? row : ""
      return success("{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[\(rows)]}}}}")
    }
    if query.contains("defaultBranchRef") {
      return success(
        GitHubHTTPTestPayload.wrap(
          """
          {"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository",
          "defaultBranchRef":{"name":"main"},"mergeCommitAllowed":true,
          "squashMergeAllowed":true,"rebaseMergeAllowed":true,
          "viewerDefaultMergeMethod":"MERGE"}
          """, kind: .repository))
    }
    if query.contains("isCrossRepository") {
      return success(GitHubHTTPTestPayload.wrap(row, kind: .pullRequestDetail))
    }
    if query.contains("qualifiedName") {
      return success(
        """
        {"data":{"repository":{"owner":{"__typename":"User","login":"owner"},
        "ref":{"target":{"oid":"\(String(repeating: "b", count: 40))"}}}}}
        """)
    }
    return success(
      """
      {"data":{"repository":{"pullRequest":{"baseRefName":"main",
      "viewerCanEnableAutoMerge":true,"mergeQueue":\(mergeQueue),
      "mergeQueueEntry":null,"autoMergeRequest":null}}}}
      """)
  }

  private var row: String {
    """
    {"number":12,"title":"\(title)","state":"\(state)","isDraft":false,
    "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
    "headRepository":{"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository"},
    "isCrossRepository":false,"mergeable":"\(mergeable)",
    "reviewDecision":"\(reviewDecision)",
    "url":"https://github.com/owner/repository/pull/12","updatedAt":"\(updatedAt)"}
    """
  }

  private func success(_ json: String) -> GitHubHTTPResult {
    .init(body: Data(json.utf8), statusCode: 200)
  }
}
