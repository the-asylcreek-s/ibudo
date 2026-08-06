import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalBranchSelectionHostedAppTests: XCTestCase {
  func testPayloadChangesDoNotRevalidateBranchSelection() async throws {
    var revalidationCount = 0
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic",
            defaultBaseRefName: "main"),
          revalidate: { _ in
            revalidationCount += 1
            return GitHubCreatePullRequestFormValidation(
              consequenceTitle: "Create PR", selectionIsValid: true)
          }))
    }
    try await waitForGitHubModal {
      coordinator.windowForTesting?.isVisible == true && revalidationCount == 1
    }

    coordinator.createStateForTesting?.title = "Exact title"
    coordinator.createFormDidChange()
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(revalidationCount, 1)
    XCTAssertTrue(coordinator.createStateForTesting?.canSubmit == true)

    coordinator.createStateForTesting?.body = "Description"
    coordinator.createFormDidChange()
    coordinator.createStateForTesting?.draft = true
    coordinator.createFormDidChange()
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(revalidationCount, 1)

    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testRemotePickerOnlyAppearsForUnpublishedLocalHeadWithMultipleRemotes() throws {
    let unpublished = branchChoice(
      fullRef: "refs/heads/topic", refName: "topic", kind: .local, oid: "a")
    let published = branchChoice(
      fullRef: "refs/heads/ready", refName: "ready", kind: .local, oid: "b",
      upstream: "refs/remotes/origin/ready")
    let remoteTracking = branchChoice(
      fullRef: "refs/remotes/fork/ready", refName: "ready",
      kind: .remoteTracking, remote: "fork", repository: "alice/widgets", oid: "c")

    let multiple = GitHubCreatePullRequestFormState(
      presentation: branchPresentation(
        heads: [unpublished], selected: unpublished, remotes: ["fork", "origin"]))
    XCTAssertTrue(multiple.showsRemotePicker)
    XCTAssertNil(multiple.remoteName)

    let single = GitHubCreatePullRequestFormState(
      presentation: branchPresentation(
        heads: [unpublished], selected: unpublished, remotes: ["origin"]))
    XCTAssertFalse(single.showsRemotePicker)
    XCTAssertEqual(single.remoteName, "origin")

    let upstream = GitHubCreatePullRequestFormState(
      presentation: branchPresentation(
        heads: [published], selected: published, remotes: ["fork", "origin"]))
    XCTAssertFalse(upstream.showsRemotePicker)
    XCTAssertEqual(upstream.remoteName, "origin")

    let tracking = GitHubCreatePullRequestFormState(
      presentation: branchPresentation(
        heads: [remoteTracking, unpublished], selected: remoteTracking,
        remotes: ["fork", "origin"]))
    XCTAssertFalse(tracking.showsRemotePicker)
    XCTAssertEqual(tracking.remoteName, "fork")

    tracking.headFullRef = unpublished.fullRefName
    XCTAssertTrue(tracking.showsRemotePicker)
    XCTAssertNil(tracking.remoteName)
  }

  func testCreateHeaderBranchesAreAuthoritativeFormValues() async throws {
    let localHead = branchChoice(
      fullRef: "refs/heads/topic", refName: "topic", kind: .local, oid: "a")
    let remoteHead = branchChoice(
      fullRef: "refs/remotes/fork/ready", refName: "ready",
      kind: .remoteTracking, remote: "fork", repository: "alice/widgets", oid: "b")
    let main = branchChoice(
      fullRef: "refs/remotes/origin/main", refName: "main",
      kind: .remoteTracking, remote: "origin", repository: "acme/widgets", oid: "c")
    let release = branchChoice(
      fullRef: "refs/remotes/origin/release", refName: "release",
      kind: .remoteTracking, remote: "origin", repository: "acme/widgets", oid: "d")
    var validatedValues: [GitHubCreatePullRequestFormValue] = []
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic",
            defaultBaseRefName: "main",
            headBranches: [localHead, remoteHead], baseBranches: [main, release],
            selectedHeadFullRef: localHead.fullRefName,
            selectedBaseFullRef: main.fullRefName),
          revalidate: { value in
            validatedValues.append(value)
            return GitHubCreatePullRequestFormValidation(
              consequenceTitle: "Create PR", selectionIsValid: true,
              feedback: "Selected branches can be compared.",
              feedbackKind: .info)
          }))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertEqual(coordinator.createStateForTesting?.headBranches, [localHead, remoteHead])
    XCTAssertEqual(coordinator.createStateForTesting?.baseBranches, [main, release])

    coordinator.createStateForTesting?.title = "Exact"
    coordinator.createStateForTesting?.headFullRef = remoteHead.fullRefName
    coordinator.createStateForTesting?.baseFullRef = release.fullRefName
    coordinator.createSelectionDidChange()
    try await waitForGitHubModal {
      validatedValues.last?.headBranch == remoteHead
        && validatedValues.last?.baseBranch == release
        && coordinator.createStateForTesting?.feedbackKind == .info
    }
    XCTAssertEqual(coordinator.createValue().headBranch, remoteHead)
    XCTAssertEqual(coordinator.createValue().baseBranch, release)
    XCTAssertEqual(coordinator.createValue().remoteName, "fork")

    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  private func branchChoice(
    fullRef: String, refName: String, kind: GitBranchKind,
    remote: String? = nil, repository: String? = nil, oid: Character,
    upstream: String? = nil
  ) -> GitHubCreateBranchChoice {
    GitHubCreateBranchChoice(
      fullRefName: fullRef, refName: refName,
      displayName: kind == .local ? refName : "\(remote ?? "")/\(refName)",
      kind: kind,
      objectID: try! GitObjectID(String(repeating: String(oid), count: 40)),
      remoteName: remote,
      repositoryID: repository.flatMap {
        try? GitHubRepositoryID(host: "github.com", nameWithOwner: $0)
      },
      upstreamFullRefName: upstream)
  }

  private func branchPresentation(
    heads: [GitHubCreateBranchChoice], selected: GitHubCreateBranchChoice,
    remotes: [String]
  ) -> GitHubCreatePullRequestFormPresentation {
    GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: selected.refName,
      defaultBaseRefName: "main", remoteNames: remotes,
      headBranches: heads, selectedHeadFullRef: selected.fullRefName)
  }
}
