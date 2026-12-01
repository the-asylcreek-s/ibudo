import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitHubCreatePullRequestFormStateTests: XCTestCase {
  private let topic = branch("refs/heads/topic", kind: .local)
  private let other = branch("refs/heads/other", kind: .local)
  private let develop = branch(
    "refs/remotes/origin/develop", kind: .remoteTracking, remote: "origin")
  private let main = branch("refs/remotes/origin/main", kind: .remoteTracking, remote: "origin")

  func testRetainedChoicesSurviveLoadingWhenSheetOpensIncomplete() {
    let state = GitHubCreatePullRequestFormState(
      presentation: presentation(heads: [topic, other], bases: [], remotes: []), isLoading: true)
    state.apply(retained(head: other, base: develop, remote: "upstream"))

    XCTAssertEqual(state.remoteName, "upstream")
    state.finishLoading(
      presentation(
        heads: [topic, other, develop], bases: [develop, main],
        remotes: ["origin", "upstream"], selectedHead: topic, selectedBase: main))

    XCTAssertEqual(state.headFullRef, other.fullRefName)
    XCTAssertEqual(state.baseFullRef, develop.fullRefName)
    XCTAssertEqual(state.remoteName, "upstream")
  }

  func testRetainedChoicesSurviveLoadingWhenSheetOpensComplete() {
    let complete = presentation(
      heads: [topic, other], bases: [develop, main], remotes: ["origin", "upstream"],
      selectedHead: topic, selectedBase: main)
    let state = GitHubCreatePullRequestFormState(presentation: complete, isLoading: true)
    state.apply(retained(head: other, base: develop, remote: "upstream"))
    state.finishLoading(complete)

    XCTAssertEqual(state.headFullRef, other.fullRefName)
    XCTAssertEqual(state.baseFullRef, develop.fullRefName)
    XCTAssertEqual(state.remoteName, "upstream")
  }

  func testRetainedRemoteSurvivesLoadingWhenSyncShowedOneRemote() {
    let state = GitHubCreatePullRequestFormState(
      presentation: presentation(heads: [topic], bases: [], remotes: ["fork"]), isLoading: true)
    state.apply(retained(head: topic, base: develop, remote: "origin"))

    XCTAssertEqual(state.remoteName, "origin")
    state.finishLoading(
      presentation(
        heads: [topic, develop], bases: [develop, main], remotes: ["fork", "origin"],
        selectedHead: topic, selectedBase: main))

    XCTAssertEqual(state.remoteName, "origin")
  }

  func testRetainedHeadThatNoLongerExistsFallsBackToLoadedDefault() {
    let gone = branch("refs/heads/gone", kind: .local)
    let state = GitHubCreatePullRequestFormState(
      presentation: presentation(heads: [topic, gone], bases: [], remotes: []), isLoading: true)
    state.apply(retained(head: gone, base: develop, remote: nil))
    state.finishLoading(
      presentation(
        heads: [topic], bases: [develop, main], remotes: ["origin"],
        selectedHead: topic, selectedBase: main))

    XCTAssertEqual(state.headFullRef, topic.fullRefName)
    XCTAssertEqual(state.baseFullRef, develop.fullRefName)
  }

  func testRetainedBaseThatNoLongerExistsFallsBackToLoadedDefault() {
    let state = GitHubCreatePullRequestFormState(
      presentation: presentation(heads: [topic], bases: [], remotes: []), isLoading: true)
    state.apply(retained(head: topic, base: develop, remote: nil))
    state.finishLoading(
      presentation(
        heads: [topic], bases: [main], remotes: ["origin"],
        selectedHead: topic, selectedBase: main))

    XCTAssertEqual(state.baseFullRef, main.fullRefName)
  }

  func testRetainedTitleAndBodyAreNotReplacedBySuggestion() {
    let state = GitHubCreatePullRequestFormState(
      presentation: presentation(heads: [topic], bases: [], remotes: []), isLoading: true)
    state.apply(retained(head: topic, base: nil, remote: nil))
    state.finishLoading(
      presentation(
        heads: [topic], bases: [main], remotes: ["origin"], selectedHead: topic,
        selectedBase: main, title: "Suggested", body: "Suggested body"))

    XCTAssertEqual(state.title, "Retained")
    XCTAssertEqual(state.body, "Retained body")
  }

  private func retained(
    head: GitHubCreateBranchChoice?, base: GitHubCreateBranchChoice?, remote: String?
  ) -> GitHubCreatePullRequestFormValue {
    GitHubCreatePullRequestFormValue(
      title: "Retained", body: "Retained body", baseRefName: base?.refName ?? "main",
      draft: false, remoteName: remote, headBranch: head, baseBranch: base)
  }

  private func presentation(
    heads: [GitHubCreateBranchChoice], bases: [GitHubCreateBranchChoice], remotes: [String],
    selectedHead: GitHubCreateBranchChoice? = nil, selectedBase: GitHubCreateBranchChoice? = nil,
    title: String = "", body: String = ""
  ) -> GitHubCreatePullRequestFormPresentation {
    GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main",
      initialTitle: title, initialBody: body, remoteNames: remotes,
      headBranches: heads, baseBranches: bases,
      selectedHeadFullRef: (selectedHead ?? heads.first)?.fullRefName,
      selectedBaseFullRef: selectedBase?.fullRefName)
  }
}

private func branch(
  _ fullRef: String, kind: GitBranchKind, remote: String? = nil
) -> GitHubCreateBranchChoice {
  let prefix = kind == .local ? "refs/heads/" : "refs/remotes/\(remote ?? "")/"
  let refName = String(fullRef.dropFirst(prefix.count))
  return GitHubCreateBranchChoice(
    fullRefName: fullRef, refName: refName, displayName: refName, kind: kind,
    objectID: try! GitObjectID(String(repeating: "a", count: 40)),
    remoteName: remote, repositoryID: nil, upstreamFullRefName: nil)
}
