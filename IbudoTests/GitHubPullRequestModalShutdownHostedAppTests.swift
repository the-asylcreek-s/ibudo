import AppKit
import IbudoAppShell
import IbudoCommands
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalShutdownHostedAppTests: XCTestCase {
  func testTerminationClosesActiveModalAndInvalidatesContinuation() async throws {
    _ = NSApplication.shared
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.shutdown()
    let outcome = await task.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertNil(NSApp.modalWindow)
    XCTAssertNil(coordinator.windowForTesting)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }
}
