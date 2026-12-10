import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalMergeProgressHostedAppTests: XCTestCase {
  override func setUp() {
    super.setUp()
    GitHubModalCoordinator.beginSheetForTesting = { _, panel in panel.orderFront(nil) }
    GitHubModalCoordinator.endSheetForTesting = { _, panel in panel.orderOut(nil) }
  }

  override func tearDown() {
    GitHubModalCoordinator.beginSheetForTesting = nil
    GitHubModalCoordinator.endSheetForTesting = nil
    super.tearDown()
  }

  func testSheetStaysOpenThroughCleanupAndClosesAfterRefresh() async throws {
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      await GitHubMergeTiming.progress?(
        GitHubMergeProgress(merged: true, completed: [], failed: []))
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task { await coordinator.presentMerge(mergeRequest()) }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let state = try XCTUnwrap(coordinator.mergeStateForTesting)
    state.deleteRemoteHead = true
    state.switchesBranch = true
    coordinator.mergeFormDidChange()
    coordinator.submitForTesting()

    try await waitForGitHubModal { state.isMerged }
    XCTAssertEqual(
      state.steps.map(\.step),
      [.merge, .cleanup(.switchBranch), .cleanup(.deleteRemoteHead), .refresh])
    XCTAssertEqual(state.steps.map(\.title)[1], "Switch to main and pull")
    XCTAssertTrue(state.isFinished(.merge))
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)

    // The owner's cleanup finishes; the refresh after it runs while the sheet is open.
    var refreshed = false
    coordinator.afterMergeDismissal(formID: "merge-form") { refreshed = true }
    XCTAssertTrue(refreshed)
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    coordinator.mergeCleanupDidFinish(formID: "merge-form")

    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertFalse(coordinator.windowForTesting?.isVisible == true)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testCleanupIssuesShowInTheOpenSheet() async throws {
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      await GitHubMergeTiming.progress?(
        GitHubMergeProgress(merged: true, completed: [], failed: []))
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task { await coordinator.presentMerge(mergeRequest()) }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let state = try XCTUnwrap(coordinator.mergeStateForTesting)
    state.deleteRemoteHead = true
    coordinator.submitForTesting()
    try await waitForGitHubModal { state.isMerged }

    coordinator.showMergeCleanupIssues("Delete branch on GitHub: refused")
    coordinator.mergeCleanupDidFinish(formID: "merge-form")

    XCTAssertEqual(state.resultTitle, "Merge completed with cleanup issues")
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testRefusedMergeRedrawsTheSheetWithoutItsSteps() async throws {
    let sheet = SheetBox()
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      // Draw the step list before the refusal clears it, as a real merge does.
      await MainActor.run { sheet.draw() }
      return .unavailable(
        ActionUnavailable(
          reason: "The pull request merge was not applied.",
          diagnosticCode: "github_merge_not_applied"))
    })
    sheet.coordinator = coordinator
    let task = Task { await coordinator.presentMerge(mergeRequest()) }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let state = try XCTUnwrap(coordinator.mergeStateForTesting)
    state.deleteRemoteHead = true
    state.switchesBranch = true
    coordinator.mergeFormDidChange()
    coordinator.submitForTesting()

    try await waitForGitHubModal { state.feedback != nil }
    sheet.draw()
    XCTAssertTrue(state.steps.isEmpty)
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    coordinator.cancelForTesting()
    _ = await task.value
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  private func mergeRequest() -> GitHubMergeModalRequest {
    GitHubMergeModalRequest(
      targetID: "merge-target", formID: "merge-form",
      context: githubModalContext(),
      presentation: GitHubMergePullRequestFormPresentation(
        targetTitle: "Exact title", baseTitle: "main", headTitle: "topic",
        allowedMethods: [.squash], selectedMethod: .squash,
        canDeleteRemoteHead: true, switchTargets: ["main"], selectedSwitchTarget: "main",
        pullRequestNumber: 7))
  }
}

@MainActor
private final class SheetBox {
  weak var coordinator: GitHubModalCoordinator?

  func draw() {
    guard let view = coordinator?.windowForTesting?.contentView else { return }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
  }
}
