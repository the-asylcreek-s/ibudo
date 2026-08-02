import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalStressHostedAppTests: XCTestCase {
  func testRepeatedSequentialModalSessionsEndBeforeRetiringPanels() async throws {
    _ = NSApplication.shared
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })

    for index in 0..<3 {
      let createCancel = Task {
        await coordinator.presentCreate(createRequest("cancel-\(index)"))
      }
      try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
      coordinator.cancelButtonForTesting?.performClick(nil)
      let cancelled = await createCancel.value
      XCTAssertEqual(cancelled, .cancelled)

      let createSubmit = Task {
        await coordinator.presentCreate(createRequest("submit-\(index)"))
      }
      try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
      coordinator.titleForTesting?.stringValue = "PR \(index)"
      coordinator.createFormDidChange()
      try await waitForGitHubModal { coordinator.submitButtonForTesting?.isEnabled == true }
      coordinator.submitButtonForTesting?.performClick(nil)
      let created = await createSubmit.value
      XCTAssertEqual(created, .succeeded)

      let mergeCancel = Task {
        await coordinator.presentMerge(mergeRequest(index))
      }
      try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
      coordinator.cancelButtonForTesting?.performClick(nil)
      let mergeCancelled = await mergeCancel.value
      XCTAssertEqual(mergeCancelled, .cancelled)

      let confirmation = Task {
        await coordinator.presentConfirmation(confirmationRequest(index))
      }
      try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
      coordinator.submitButtonForTesting?.performClick(nil)
      let confirmed = await confirmation.value
      XCTAssertEqual(confirmed, .succeeded)
    }

    let events = coordinator.lifecycleEventsForTesting
    XCTAssertEqual(events.filter { $0 == "begin" }.count, 12)
    XCTAssertEqual(events.filter { $0 == "end" }.count, 12)
    XCTAssertEqual(events.filter { $0 == "orderOut" }.count, 12)
    for endIndex in events.indices where events[endIndex] == "end" {
      XCTAssertEqual(events[events.index(after: endIndex)], "orderOut")
    }
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  private func createRequest(_ suffix: String) -> GitHubCreateModalRequest {
    GitHubCreateModalRequest(
      targetID: "create-\(suffix)", formID: "form-\(suffix)",
      context: githubModalContext(),
      presentation: GitHubCreatePullRequestFormPresentation(
        repositoryTitle: "acme/widgets", headTitle: "topic",
        defaultBaseRefName: "main"))
  }

  private func mergeRequest(_ index: Int) -> GitHubMergeModalRequest {
    GitHubMergeModalRequest(
      targetID: "merge-\(index)", formID: "merge-form-\(index)",
      context: githubModalContext(),
      presentation: GitHubMergePullRequestFormPresentation(
        targetTitle: "#\(index) PR", baseTitle: "main", headTitle: "fork:topic",
        allowedMethods: [.squash], selectedMethod: .squash))
  }

  private func confirmationRequest(_ index: Int) -> GitHubConfirmationModalRequest {
    GitHubConfirmationModalRequest(
      actionID: "github.close_pull_request", targetID: "close-\(index)",
      context: githubModalContext(),
      prompt: ActionConfirmationPrompt(
        id: "confirmation-\(index)", title: "Close Pull Request",
        message: "Close #\(index).", destructive: true))
  }
}
