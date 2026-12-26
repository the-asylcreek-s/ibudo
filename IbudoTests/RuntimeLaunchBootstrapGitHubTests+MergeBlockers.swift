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
    _ = NSApplication.shared
    GitHubProductionWorkflowCoordinator.mergeRefreshTimingForTesting = .init(
      tick: .milliseconds(5), waiting: .seconds(60), blocked: .seconds(60))
    defer { GitHubProductionWorkflowCoordinator.mergeRefreshTimingForTesting = nil }
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubMergeBlockersRunner()
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner)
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
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    func pullRequest(
      _ decision: GitHubReviewDecision, title: String = "Pull request"
    ) throws -> GitHubPullRequestSummary {
      try GitHubPullRequestSummary(
        id: GitHubPullRequestID(repositoryID: repositoryID, number: 12),
        title: title, state: .open, isDraft: false,
        baseRefName: "main", headRefName: "feature",
        headObjectID: GitObjectID(String(repeating: "a", count: 40)),
        headRepositoryID: repositoryID, crossRepository: .no,
        mergeability: .mergeable, reviewDecision: decision,
        url: URL(string: "https://github.com/owner/repository/pull/12")!,
        updatedAt: ISO8601DateFormatter().date(from: "2026-08-01T00:00:00Z")!)
    }
    let summary = try pullRequest(.reviewRequired)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: summary)
    let repository = await runtime.gitHubRepositoryStore.model(
      for: prepared.context.repositoryID)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, selection: try XCTUnwrap(repository?.selectedList),
      generation: prepared.context.contextGeneration)
    let capturedListToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let listToken = try XCTUnwrap(capturedListToken)
    let listAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [summary], for: listToken, source: .runtime)
    XCTAssertTrue(listAccepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
    let targetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.pullRequestTargetIDs[summary.id])
    let production = runtime.gitHubProductionWorkflowCoordinator

    let result = await runtime.gitHubWorkflowCoordinator.openMergePullRequest(
      targetID: targetID, context: actionContext)
    XCTAssertEqual(result, .succeeded)
    try await waitForMergeSheet(production) { $0.presentation.blockers == [.reviewRequired] }
    let state = try XCTUnwrap(production.modalCoordinator.mergeStateForTesting)
    XCTAssertFalse(state.canSubmit)

    // GitHub can call the merge state clean before the pull request itself reads mergeable, and
    // the click would refuse the difference.
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", mergeable: "UNKNOWN")
    state.refreshRequested = true
    try await waitForMergeSheet(production) {
      $0.presentation.blockers == [.checkingMergeability] && !$0.isRefreshing
    }
    XCTAssertFalse(state.canSubmit)

    // The user picks a method, then GitHub settles and the list behind the sheet reads it first.
    state.selectedMethod = .squash
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED")
    let settledToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let settledAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [try pullRequest(.approved)], for: try XCTUnwrap(settledToken), source: .runtime)
    XCTAssertTrue(settledAccepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
    state.refreshRequested = true
    try await waitForMergeSheet(production) { $0.presentation.blockers.isEmpty && $0.canSubmit }
    XCTAssertEqual(state.selectedMethod, .squash)
    XCTAssertFalse(state.isRefreshing)

    // The click refuses a pull request that differs from the one the sheet loaded, so a ready
    // sheet follows what the list reads behind it.
    await runner.setFacts(mergeState: "CLEAN", reviewDecision: "APPROVED", title: "Renamed")
    let renamedToken = await runtime.gitHubRepositoryStore.beginListRead(
      binding: prepared.binding, query: listQuery)
    let renamedAccepted = await runtime.gitHubRepositoryStore.acceptList(
      [try pullRequest(.approved, title: "Renamed")], for: try XCTUnwrap(renamedToken),
      source: .runtime)
    XCTAssertTrue(renamedAccepted)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: prepared.targetID)
    try await waitForMergeSheet(production) {
      $0.presentation.targetTitle.contains("Renamed") && $0.canSubmit
    }

    // A push between the two reads leaves checks about the commit before it.
    await runner.setCheckedHead(String(repeating: "c", count: 40))
    state.refreshRequested = true
    try await waitForMergeSheet(production) {
      $0.presentation.blockers == [.checkingMergeability] && !$0.canSubmit
    }

    let shouldTerminate = await runtime.applicationWillTerminate().value
    XCTAssertTrue(shouldTerminate)
    for task in production.presentationTasks.values { await task.value }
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
  }
}

/// Serves one pull request whose merge facts the test can change while the sheet is open.
actor GitHubMergeBlockersRunner: GitHubHTTPExecuting {
  private var mergeState = "BLOCKED"
  private var reviewDecision = "REVIEW_REQUIRED"
  private var mergeable = "MERGEABLE"
  private var title = "Pull request"
  private var checkedHead = String(repeating: "a", count: 40)

  func setCheckedHead(_ head: String) { checkedHead = head }

  func setFacts(
    mergeState: String, reviewDecision: String, mergeable: String = "MERGEABLE",
    title: String = "Pull request"
  ) {
    self.title = title
    self.mergeState = mergeState
    self.reviewDecision = reviewDecision
    self.mergeable = mergeable
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    let query = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
    if request.method == .get { return success("[]") }
    if query.contains("statusCheckRollup") {
      return success(
        GitHubHTTPTestPayload.emptyChecks.replacingOccurrences(of: "CLEAN", with: mergeState)
          .replacingOccurrences(of: String(repeating: "a", count: 40), with: checkedHead))
    }
    if query.contains("pullRequests(first:30") {
      return success("{\"data\":{\"repository\":{\"pullRequests\":{\"nodes\":[\(row)]}}}}")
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
      "viewerCanEnableAutoMerge":true,"mergeQueue":null,
      "mergeQueueEntry":null,"autoMergeRequest":null}}}}
      """)
  }

  private var row: String {
    """
    {"number":12,"title":"\(title)","state":"OPEN","isDraft":false,
    "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
    "headRepository":{"nameWithOwner":"owner/repository","url":"https://github.com/owner/repository"},
    "isCrossRepository":false,"mergeable":"\(mergeable)",
    "reviewDecision":"\(reviewDecision)",
    "url":"https://github.com/owner/repository/pull/12","updatedAt":"2026-08-01T00:00:00Z"}
    """
  }

  private func success(_ json: String) -> GitHubHTTPResult {
    .init(body: Data(json.utf8), statusCode: 200)
  }
}
