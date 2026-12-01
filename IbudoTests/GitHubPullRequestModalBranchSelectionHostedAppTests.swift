import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalBranchSelectionHostedAppTests: XCTestCase {
  func testCreatePullRequestHeaderStaysAtTopWithLongRepositoryAndBranches() async throws {
    let longName = String(repeating: "long-name-", count: 10)
    let state = GitHubCreatePullRequestFormState(
      presentation: GitHubCreatePullRequestFormPresentation(
        repositoryTitle: "organization/\(longName)", headTitle: "feature/\(longName)",
        defaultBaseRefName: "origin/\(longName)"))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: GitHubCreatePullRequestFormView(
      state: state, changed: {}, selectionChanged: {}, searchMetadata: { _, _ in [] },
      submit: {}, cancel: {}))
    window.makeKeyAndOrderFront(nil)
    defer {
      window.close()
      HostedAppKitFixtureLifetimePool.retain(window)
    }
    let contentView = try XCTUnwrap(window.contentView)
    contentView.layoutSubtreeIfNeeded()
    for identifier in ["github-create-head", "github-create-base"] {
      try await waitForGitHubModal {
        self.accessibilityFrame(identifier: identifier, in: contentView) != nil
      }
      let screenFrame = try XCTUnwrap(accessibilityFrame(identifier: identifier, in: contentView))
      let frame = contentView.convert(window.convertFromScreen(screenFrame), from: nil)
      XCTAssertGreaterThan(frame.height, 0)
      XCTAssertLessThan(frame.midY, 50)
    }
  }

  private func accessibilityFrame(
    identifier: String, in element: Any, depth: Int = 0
  ) -> NSRect? {
    guard depth < 20 else { return nil }
    let accessible = element as AnyObject
    if accessible.accessibilityIdentifier?() == identifier { return accessible.accessibilityFrame?() }
    let children = (accessible.accessibilityChildren?() ?? []) + ((element as? NSView)?.subviews ?? [])
    return children.lazy.compactMap {
      self.accessibilityFrame(identifier: identifier, in: $0, depth: depth + 1)
    }.first
  }

  func testMetadataSelectionSerializes() {
    let state = GitHubCreatePullRequestFormState(
      presentation: GitHubCreatePullRequestFormPresentation(
        repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main"))
    let reviewer = GitHubCreateMetadataOption(value: "alice", displayName: "Alice")
    let label = GitHubCreateMetadataOption(value: "enhancement", displayName: "enhancement")

    state.selectedReviewers = [reviewer]
    state.selectedLabels = [label]

    XCTAssertEqual(state.value.reviewerHandles, ["alice"])
    XCTAssertEqual(state.value.labelNames, ["enhancement"])
    state.selectedReviewers = []
    XCTAssertTrue(state.value.reviewerHandles.isEmpty)
  }

  func testDefaultLabelLoadsOnceTheLoadingSheetFinishes() async throws {
    struct RepositoryNotLoaded: Error {}
    var repositoryLoaded = false
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      .unavailable(ActionUnavailable(reason: "Not submitted.", diagnosticCode: "test"))
    })
    let presentation = GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: presentation, isLoading: true,
          searchMetadata: { _, _ in
            guard repositoryLoaded else { throw RepositoryNotLoaded() }
            return [GitHubCreateMetadataOption(value: "enhancement", displayName: "enhancement")]
          }))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    repositoryLoaded = true
    XCTAssertTrue(coordinator.updateCreate(formID: "form", presentation: presentation))
    try await waitForGitHubModal {
      coordinator.createStateForTesting?.selectedLabels.map { $0.value } == ["enhancement"]
    }
    coordinator.cancelForTesting()
    _ = await task.value
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testPostFailureRevalidationPreservesSubmissionFeedback() async throws {
    let validationGate = GitHubCreateModalGate()
    var revalidationCount = 0
    var coordinator: GitHubModalCoordinator!
    coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      coordinator.invalidateCreateValidation(formID: "form")
      return .unavailable(
        ActionUnavailable(
          reason: "Create was not applied.", diagnosticCode: "github_create_not_applied"))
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
            if revalidationCount > 1 { await validationGate.wait() }
            return GitHubCreatePullRequestFormValidation(
              consequenceTitle: "Create PR", selectionIsValid: true)
          }))
    }
    try await waitForGitHubModal {
      coordinator.windowForTesting?.isVisible == true && revalidationCount == 1
    }
    coordinator.createStateForTesting?.title = "Exact title"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }

    coordinator.submitForTesting()
    try await waitForGitHubModal {
      coordinator.createStateForTesting?.feedback == "Create was not applied."
    }
    await validationGate.open()
    try await waitForGitHubModal {
      revalidationCount == 2 && coordinator.createStateForTesting?.canSubmit == true
    }

    XCTAssertEqual(coordinator.createStateForTesting?.feedback, "Create was not applied.")
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testRetryClearsPreviousSubmissionFeedbackWhilePending() async throws {
    let dispatchGate = GitHubCreateModalGate()
    var dispatchCount = 0
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      dispatchCount += 1
      if dispatchCount > 1 { await dispatchGate.wait() }
      return .unavailable(
        ActionUnavailable(
          reason: "Create was not applied.", diagnosticCode: "github_create_not_applied"))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic",
            defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.createStateForTesting?.title = "Exact title"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal {
      coordinator.createStateForTesting?.feedback == "Create was not applied."
    }

    coordinator.submitForTesting()
    try await waitForGitHubModal {
      dispatchCount == 2 && coordinator.createStateForTesting?.isPending == true
    }

    XCTAssertNil(coordinator.createStateForTesting?.feedback)
    await dispatchGate.open()
    try await waitForGitHubModal { coordinator.createStateForTesting?.isPending == false }
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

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

  func testSuggestedDescriptionDefaultsAndRetainedDraftOverride() {
    let topic = branchChoice(
      fullRef: "refs/heads/topic", refName: "topic", kind: .local, oid: "b")
    let alternate = branchChoice(
      fullRef: "refs/heads/alternate", refName: "alternate", kind: .local, oid: "c")
    let main = branchChoice(
      fullRef: "refs/remotes/origin/main", refName: "main", kind: .remoteTracking,
      remote: "origin", oid: "a")
    let presentation = GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: "topic",
      defaultBaseRefName: "main", initialTitle: "Feature title",
      initialBody: "Detailed body", headBranches: [topic, alternate], baseBranches: [main],
      selectedHeadFullRef: topic.fullRefName, selectedBaseFullRef: main.fullRefName)
    let state = GitHubCreatePullRequestFormState(presentation: presentation)

    XCTAssertEqual(state.title, "Feature title")
    XCTAssertEqual(state.body, "Detailed body")
    state.headFullRef = alternate.fullRefName
    XCTAssertEqual(state.title, "")
    XCTAssertEqual(state.body, "")

    let retainedState = GitHubCreatePullRequestFormState(presentation: presentation)
    retainedState.apply(
      GitHubCreatePullRequestFormValue(
        title: "Retained title", body: "Retained body", baseRefName: "main",
        draft: false, remoteName: nil))
    retainedState.headFullRef = alternate.fullRefName

    XCTAssertEqual(retainedState.title, "Retained title")
    XCTAssertEqual(retainedState.body, "Retained body")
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

private actor GitHubCreateModalGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    waiters.forEach { $0.resume() }
    waiters.removeAll()
  }
}
