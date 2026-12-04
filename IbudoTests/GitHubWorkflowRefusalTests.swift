import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitHubWorkflowRefusalTests: XCTestCase {
  private func refusal(
    _ actionID: ActionID, state: GitHubPullRequestState = .open, headRepository: Bool = true,
    forwardedWithoutLocalHead: Bool = false
  ) throws -> String? {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let summary = try RuntimeLaunchBootstrapGitHubTests.pullRequest(
      repositoryID: repository, state: state, includeHeadRepository: headRepository)
    return GitHubWorkflowCoordinator.pullRequestRefusal(
      for: actionID, pullRequest: summary, forwardedWithoutLocalHead: forwardedWithoutLocalHead
    )?.reason
  }

  func testClosedAndMergedPullRequestsSayWhyTheirMutationsAreUnavailable() throws {
    for actionID: ActionID in [
      "github.checkout_pull_request", "github.close_pull_request",
      "github.open_merge_pull_request_modal",
    ] {
      XCTAssertEqual(try refusal(actionID, state: .closed), "Pull request is closed.")
      XCTAssertEqual(try refusal(actionID, state: .merged), "Pull request is merged.")
    }
  }

  func testDeletedHeadRepositoryOnlyBlocksCheckoutAndMerge() throws {
    for actionID: ActionID in [
      "github.checkout_pull_request", "github.open_merge_pull_request_modal",
      "github.merge_pull_request",
    ] {
      XCTAssertEqual(try refusal(actionID, headRepository: false), "The head repository was deleted.")
    }
    XCTAssertNil(try refusal("github.close_pull_request", headRepository: false))
  }

  func testForwardedUnbornHeadBlocksCheckout() throws {
    XCTAssertEqual(
      try refusal("github.checkout_pull_request", forwardedWithoutLocalHead: true),
      "The remote repository has no commits yet.")
    XCTAssertNil(try refusal("github.close_pull_request", forwardedWithoutLocalHead: true))
  }

  func testOpenAndCopyStayAvailableAndAnOrdinaryOpenPullRequestHasNoRefusal() throws {
    XCTAssertNil(try refusal("github.open_pull_request", state: .closed))
    XCTAssertNil(try refusal("github.copy_pull_request_url", state: .merged))
    XCTAssertNil(try refusal("github.checkout_pull_request"))
  }
}
