import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalHostedAppTests: XCTestCase {
  func testMergeAndConfirmationUseSheetsAndConfirmationAcceptsSeparatedCancelClick()
    async throws
  {
    _ = NSApplication.shared
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    _ = originWindow.makeFirstResponder(originResponder)
    let origin = GitPanelFocusOrigin(window: originWindow, responder: originResponder)
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })

    let merge = Task {
      await coordinator.presentMerge(
        GitHubMergeModalRequest(
          targetID: "merge", formID: "merge-form", context: githubModalContext(),
          presentation: GitHubMergePullRequestFormPresentation(
            targetTitle: "#7 Exact title", baseTitle: "main", headTitle: "topic",
            allowedMethods: [.squash], selectedMethod: .squash)),
        origin: origin)
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let mergeSheet = try XCTUnwrap(coordinator.windowForTesting)
    XCTAssertTrue(originWindow.attachedSheet === mergeSheet)
    XCTAssertNil(NSApp.modalWindow)
    coordinator.cancelForTesting()
    let mergeOutcome = await merge.value
    XCTAssertEqual(mergeOutcome, .cancelled)

    originWindow.makeKeyAndOrderFront(nil)
    let confirmation = Task {
      await coordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.close_pull_request", targetID: "close",
          context: githubModalContext(),
          prompt: ActionConfirmationPrompt(
            id: "close", title: "Close Pull Request", message: "Close #7.",
            destructive: true)),
        origin: origin)
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let confirmationSheet = try XCTUnwrap(coordinator.windowForTesting)
    XCTAssertTrue(originWindow.attachedSheet === confirmationSheet)
    XCTAssertNil(NSApp.modalWindow)
    coordinator.cancelForTesting()
    let confirmationOutcome = await confirmation.value
    XCTAssertEqual(confirmationOutcome, .cancelled)

    coordinator.shutdown()
    originWindow.close()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
  }

  func testCreateRequiresExplicitRemoteSelectionAndRevalidatesLabel() async throws {
    GitHubModalCoordinator.beginSheetForTesting = { _, panel in panel.orderFront(nil) }
    GitHubModalCoordinator.endSheetForTesting = { _, panel in panel.orderOut(nil) }
    defer {
      GitHubModalCoordinator.beginSheetForTesting = nil
      GitHubModalCoordinator.endSheetForTesting = nil
    }
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic",
            defaultBaseRefName: "main", remoteNames: ["fork", "origin"],
            consequenceTitle: "Select Remote"),
          revalidate: { value in
            GitHubCreatePullRequestFormValidation(
              consequenceTitle: value.remoteName == nil ? "Select Remote" : "Publish & Create PR",
              selectionIsValid: value.remoteName != nil)
          }))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertNil(coordinator.createStateForTesting?.remoteName)
    XCTAssertNil(coordinator.createValue().remoteName)
    coordinator.createStateForTesting?.title = "Exact"
    coordinator.createFormDidChange()
    try await waitForGitHubModal {
      coordinator.createStateForTesting?.submitTitle == "Select Remote"
    }
    XCTAssertFalse(coordinator.createStateForTesting?.canSubmit == true)

    coordinator.createStateForTesting?.remoteName = "origin"
    coordinator.createSelectionDidChange()
    try await waitForGitHubModal {
      coordinator.createStateForTesting?.submitTitle == "Publish & Create PR"
        && coordinator.createStateForTesting?.canSubmit == true
    }
    XCTAssertEqual(coordinator.createValue().remoteName, "origin")
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)

    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testCreateSheetUsesRealControlsAndDispatchesOpaqueForm() async throws {
    _ = NSApplication.shared
    // The host app applies the user's interface font size; the sheet's size assumes the default.
    let originalFonts = FontState.shared.fonts
    FontState.shared.apply(FontResolver.resolve(FontPreferences(), ghostty: nil))
    defer { FontState.shared.apply(originalFonts) }
    var requests: [(ActionRequest, ActionDispatchConfirmation)] = []
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, confirmation in
      requests.append((request, confirmation))
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "create-target", formID: "create-form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic @ 0123456",
            defaultBaseRefName: "main", remoteNames: ["origin", "fork"],
            selectedRemoteName: "fork", consequenceTitle: "Publish & Create PR")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let panel = try XCTUnwrap(coordinator.windowForTesting)
    XCTAssertNotNil(panel.sheetParent)
    XCTAssertNil(NSApp.modalWindow)
    XCTAssertEqual(panel.frame.width, 760, accuracy: 0.5)
    XCTAssertEqual(panel.frame.height, 460, accuracy: 0.5)
    coordinator.createStateForTesting?.title = "  Exact title  "
    coordinator.createStateForTesting?.body = "Body"
    coordinator.createStateForTesting?.draft = true
    coordinator.createStateForTesting?.selectedReviewers = [
      GitHubCreateMetadataOption(value: "alice", displayName: "Alice")
    ]
    coordinator.createStateForTesting?.selectedAssignees = [
      GitHubCreateMetadataOption(value: "@me", displayName: "@me")
    ]
    coordinator.createStateForTesting?.selectedLabels = [
      GitHubCreateMetadataOption(value: "enhancement", displayName: "enhancement")
    ]
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    XCTAssertEqual(coordinator.createValue().reviewerHandles, ["alice"])
    XCTAssertEqual(coordinator.createValue().assigneeLogins, ["@me"])
    XCTAssertEqual(coordinator.createValue().labelNames, ["enhancement"])
    coordinator.submitForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertEqual(
      requests.map(\.0),
      [
        ActionRequest(
          id: "github.create_pull_request",
          payload: ["target_id": .string("create-target"), "form_id": .string("create-form")])
      ])
    XCTAssertEqual(requests.map(\.1), [.none])
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

}

@MainActor
final class GitHubPullRequestModalRetentionHostedAppTests: XCTestCase {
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
  func testCreateDispatchSucceedsOnlyForAppliedClearOutcome() {
    XCTAssertEqual(
      GitHubProductionWorkflowCoordinator.createDispatchResult(
        outcome: .applied, failure: nil, formDisposition: .clear
      ).dispatchResult,
      .succeeded)
    for outcome in [GitHubMutationOutcome.notApplied, .unresolved] {
      let result = GitHubProductionWorkflowCoordinator.createDispatchResult(
        outcome: outcome, failure: nil, formDisposition: .retain)
      guard case .unavailable = result.dispatchResult else {
        return XCTFail("Expected retained create outcome to remain in the modal")
      }
      XCTAssertEqual(result.outcome, outcome)
    }
  }

  func testMutationDispatchSucceedsOnlyForAppliedCompleteOutcome() throws {
    for action in ["close", "merge"] {
      for outcome in [GitHubMutationOutcome.notApplied, .unresolved] {
        let result = GitHubProductionWorkflowCoordinator.mutationDispatchResult(
          outcome: outcome, failurePresent: false, cleanup: nil, action: action)
        guard case .unavailable = result.dispatchResult else {
          return XCTFail("Expected \(action) \(outcome) to remain in the modal")
        }
        XCTAssertEqual(result.outcome, outcome)
      }
    }

    let partial = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead],
      completed: [.switchBranch])
    let result = GitHubProductionWorkflowCoordinator.mutationDispatchResult(
      outcome: .applied, failurePresent: false, cleanup: partial,
      cleanupSteps: [
        GitHubMergeCleanupStepResult(step: .switchBranch, status: .completed),
        GitHubMergeCleanupStepResult(
          step: .deleteLocalHead, status: .failed,
          message: "The branch changed before deletion."),
        GitHubMergeCleanupStepResult(step: .deleteRemoteHead, status: .completed),
      ], action: "merge")
    guard case .unavailable(let unavailable) = result.dispatchResult else {
      return XCTFail("Expected partial cleanup to remain in the modal")
    }
    XCTAssertEqual(result.outcome, .applied)
    XCTAssertEqual(unavailable.diagnosticCode, "github_merge_cleanup_incomplete")
    XCTAssertTrue(
      unavailable.reason.contains("Completed: Switch branch and fast-forward"))
    XCTAssertTrue(
      unavailable.reason.contains(
        "Failed: Delete local branch — The branch changed before deletion."))
    XCTAssertTrue(unavailable.reason.contains("Completed: Delete remote branch"))

    let persistenceFailure = GitHubProductionWorkflowCoordinator.mutationDispatchResult(
      outcome: nil, failurePresent: true, cleanup: nil, action: "close",
      terminationBlocked: true)
    XCTAssertEqual(persistenceFailure.outcome, .unresolved)
    guard case .unavailable(let persistenceUnavailable) = persistenceFailure.dispatchResult else {
      return XCTFail("Expected unresolved persistence failure")
    }
    XCTAssertEqual(persistenceUnavailable.diagnosticCode, "github_close_unresolved")
    XCTAssertTrue(persistenceUnavailable.reason.contains("unresolved"))
  }

  func testCreateFailureReportsSuccessfulPushConsequence() {
    let metadataPartial = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: .applied,
      failure: .metadataUpdateFailed("could not add requested reviewer"),
      formDisposition: .clear)
    guard case .unavailable(let metadataUnavailable) = metadataPartial.dispatchResult else {
      return XCTFail("Expected partial metadata result")
    }
    XCTAssertEqual(metadataPartial.outcome, .applied)
    XCTAssertEqual(metadataUnavailable.diagnosticCode, "github_create_metadata_incomplete")
    XCTAssertTrue(metadataUnavailable.reason.contains("pull request was created"))

    let rejected = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: .notApplied,
      failure: .rejected("No commits between main and topic"),
      formDisposition: .retain)
    guard case .unavailable(let rejectedUnavailable) = rejected.dispatchResult else {
      return XCTFail("Expected rejected Create failure")
    }
    XCTAssertEqual(rejectedUnavailable.diagnosticCode, "github_create_rejected")
    XCTAssertEqual(rejectedUnavailable.reason, "No commits between main and topic")

    let result = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: .notApplied, failure: .createNotStarted, pushSucceeded: true,
      formDisposition: .retain)
    guard case .unavailable(let unavailable) = result.dispatchResult else {
      return XCTFail("Expected retained Create failure")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "github_create_pushed_not_created")
    XCTAssertTrue(unavailable.reason.contains("branch was pushed"))

    let persistenceFailure = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: nil, failure: .persistenceFailed, terminationBlocked: true,
      formDisposition: .retain)
    XCTAssertEqual(persistenceFailure.outcome, .unresolved)
    guard case .unavailable(let persistenceUnavailable) = persistenceFailure.dispatchResult else {
      return XCTFail("Expected unresolved persistence failure")
    }
    XCTAssertEqual(persistenceUnavailable.diagnosticCode, "github_create_unresolved")
    XCTAssertTrue(persistenceUnavailable.reason.contains("unresolved"))

    let pushedPersistenceFailure = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: nil, failure: .persistenceFailed, pushSucceeded: true,
      terminationBlocked: true, formDisposition: .retain)
    guard case .unavailable(let pushedUnavailable) = pushedPersistenceFailure.dispatchResult else {
      return XCTFail("Expected unresolved pushed persistence failure")
    }
    XCTAssertEqual(pushedPersistenceFailure.outcome, .unresolved)
    XCTAssertEqual(pushedUnavailable.diagnosticCode, "github_create_unresolved")
    XCTAssertTrue(pushedUnavailable.reason.contains("branch was pushed"))
    XCTAssertTrue(pushedUnavailable.reason.contains("creation is unresolved"))
    XCTAssertFalse(pushedUnavailable.reason.contains("was not created"))
  }

  func testCreateFailureRetainsFieldsAndReenablesControls() async throws {
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Create was not applied.", diagnosticCode: "github_create_not_applied"))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.createStateForTesting?.title = "Keep me"
    coordinator.createStateForTesting?.body = "Keep body"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.createStateForTesting?.feedback != nil }
    XCTAssertEqual(coordinator.createStateForTesting?.feedbackKind, .error)
    XCTAssertEqual(coordinator.createStateForTesting?.title, "Keep me")
    XCTAssertEqual(coordinator.createStateForTesting?.body, "Keep body")
    XCTAssertTrue(coordinator.createStateForTesting?.canSubmit == true)
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    XCTAssertEqual(coordinator.createStateForTesting?.title, "")
    XCTAssertEqual(coordinator.createStateForTesting?.body, "")
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testUnresolvedCreateRetainsFieldsAndDisablesRetryAndRevalidation() async throws {
    var dispatchCount = 0
    var revalidationCount = 0
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      dispatchCount += 1
      return .unavailable(
        ActionUnavailable(
          reason: "The branch was pushed, but pull request creation is unresolved.",
          diagnosticCode: "github_create_unresolved"))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main"),
          revalidate: { _ in
            revalidationCount += 1
            return GitHubCreatePullRequestFormValidation(
              consequenceTitle: "Create Pull Request", selectionIsValid: true)
          }))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.createStateForTesting?.title = "Keep me"
    coordinator.createStateForTesting?.body = "Keep body"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    let revalidationCountBeforeSubmit = revalidationCount
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.createStateForTesting?.feedback != nil }

    XCTAssertEqual(coordinator.createStateForTesting?.title, "Keep me")
    XCTAssertEqual(coordinator.createStateForTesting?.body, "Keep body")
    XCTAssertEqual(
      coordinator.createStateForTesting?.feedback,
      "The branch was pushed, but pull request creation is unresolved. "
        + "Close this dialog, Sync, and reopen the action before trying again.")
    XCTAssertFalse(coordinator.createStateForTesting?.canSubmit == true)
    XCTAssertEqual(dispatchCount, 1)
    XCTAssertEqual(revalidationCount, revalidationCountBeforeSubmit)

    coordinator.createStateForTesting?.title = "Still retained"
    coordinator.createStateForTesting?.body = "Updated body"
    coordinator.createFormDidChange()
    coordinator.createSelectionDidChange()
    await Task.yield()
    XCTAssertEqual(revalidationCount, revalidationCountBeforeSubmit)
    XCTAssertFalse(coordinator.createStateForTesting?.canSubmit == true)
    coordinator.submitForTesting()
    await Task.yield()
    XCTAssertEqual(dispatchCount, 1)

    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)

    let retry = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "retry", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal {
      coordinator.windowForTesting?.isVisible == true
        && coordinator.createStateForTesting?.title == "Still retained"
    }
    XCTAssertEqual(coordinator.createStateForTesting?.body, "Updated body")
    coordinator.cancelForTesting()
    let retryOutcome = await retry.value
    XCTAssertEqual(retryOutcome, .cancelled)

    let ordinary = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "ordinary", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertEqual(coordinator.createStateForTesting?.title, "")
    XCTAssertEqual(coordinator.createStateForTesting?.body, "")
    coordinator.cancelForTesting()
    let ordinaryOutcome = await ordinary.value
    XCTAssertEqual(ordinaryOutcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testCreatedPullRequestWithIncompleteMetadataDoesNotRetainForm() async throws {
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "The pull request was created, but metadata was incomplete.",
          diagnosticCode: "github_create_metadata_incomplete"))
    })
    let task = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "form", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.createStateForTesting?.title = "Created PR"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.createStateForTesting?.feedback != nil }
    XCTAssertFalse(coordinator.createStateForTesting?.canSubmit == true)
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)

    let retry = Task {
      await coordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: "target", formID: "retry", context: githubModalContext(),
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertEqual(coordinator.createStateForTesting?.title, "")
    coordinator.cancelForTesting()
    let retryOutcome = await retry.value
    XCTAssertEqual(retryOutcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testFailedLoadKeepsDraftRetainedFromEarlierSubmission() async throws {
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Creation is unresolved.", diagnosticCode: "github_create_unresolved"))
    })
    let presentation = GitHubCreatePullRequestFormPresentation(
      repositoryTitle: "acme/widgets", headTitle: "topic", defaultBaseRefName: "main")
    func present(_ formID: String, isLoading: Bool = false) -> Task<GitHubModalOutcome, Never> {
      Task {
        await coordinator.presentCreate(
          GitHubCreateModalRequest(
            targetID: "target", formID: formID, context: githubModalContext(),
            presentation: presentation, isLoading: isLoading,
            revalidate: { _ in
              GitHubCreatePullRequestFormValidation(
                consequenceTitle: "Create Pull Request", selectionIsValid: true)
            }))
      }
    }
    let first = present("first")
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.createStateForTesting?.title = "Keep me"
    coordinator.createFormDidChange()
    try await waitForGitHubModal { coordinator.createStateForTesting?.canSubmit == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.createStateForTesting?.feedback != nil }
    coordinator.cancelForTesting()
    _ = await first.value

    let failed = present("failed", isLoading: true)
    try await waitForGitHubModal { coordinator.createStateForTesting?.title == "Keep me" }
    coordinator.failCreateLoading(formID: "failed", message: "Remotes could not be read.")
    coordinator.cancelForTesting()
    _ = await failed.value

    let reopened = present("reopened")
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertEqual(coordinator.createStateForTesting?.title, "Keep me")
    coordinator.cancelForTesting()
    _ = await reopened.value
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testMergePartialCleanupRetainsModalAndShowsConsequence() async throws {
    var dispatchCount = 0
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      dispatchCount += 1
      return .unavailable(
        ActionUnavailable(
          reason: "Pull request merged, but 1 of 3 cleanup steps completed.",
          diagnosticCode: "github_merge_cleanup_incomplete"))
    })
    let task = Task {
      await coordinator.presentMerge(
        GitHubMergeModalRequest(
          targetID: "target", formID: "form",
          context: githubModalContext(),
          presentation: GitHubMergePullRequestFormPresentation(
            targetTitle: "acme/widgets #7 · Partial cleanup",
            baseTitle: "main", headTitle: "topic", allowedMethods: [.squash],
            selectedMethod: .squash, isSubmissionEnabled: true)))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.mergeStateForTesting?.resultDetails != nil }
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    XCTAssertEqual(
      coordinator.mergeStateForTesting?.resultDetails,
      "Pull request merged, but 1 of 3 cleanup steps completed.")
    XCTAssertEqual(
      coordinator.mergeStateForTesting?.resultTitle,
      "Merge completed with cleanup issues")
    XCTAssertNil(coordinator.mergeStateForTesting?.feedback)
    XCTAssertTrue(coordinator.mergeStateForTesting?.isTerminal == true)
    coordinator.submitForTesting()
    await Task.yield()
    XCTAssertEqual(dispatchCount, 1)
    XCTAssertNotNil(coordinator.mergeFormValue("form"))
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

}

@MainActor
final class GitHubPullRequestModalMergeHostedAppTests: XCTestCase {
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

  func testBaseSwitchResolvesExactRepositoryRemoteWithoutConfiguredUpstream() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let summary = try mergeSummary(base: base, head: fork, oid: oid)
    let branch = GitBranchEntry(
      fullRefName: "refs/heads/main", displayName: "main", kind: .local,
      objectID: oid)
    let repositories = ["origin": base, "fork": fork]

    XCTAssertEqual(
      GitHubProductionWorkflowCoordinator.mergeSwitchRemote(
        branch: branch, summary: summary, repositories: repositories),
      try GitHubMergeSwitchRemote(
        remoteName: "origin", fullRef: "refs/heads/main", repositoryID: base))
  }

  func testMergePresentationBindsOrdinaryQueueAndCleanupAuthority() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let summary = try mergeSummary(base: base, head: fork, oid: oid)
    let localHead = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/topic", objectID: oid)
    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/main", objectID: oid)
    let alphabeticTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/aaa", objectID: oid)
    let remoteHead = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/topic", objectID: oid)
    let cleanup = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: localHead, pullRequestLocalHead: localHead,
      pullRequestLocalHeadIsCurrent: true,
      switchTargets: ["aaa": alphabeticTarget, "main": switchTarget],
      remoteHead: remoteHead)
    let ordinary = try GitHubPullRequestMergeAuthority(
      repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.rebase, .squash], defaultMethod: .rebase))

    let presentation = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: ordinary, cleanup: cleanup,
      checks: GitHubCheckSummary(counts: try GitHubCheckCounts(), mergeState: .clean))

    XCTAssertEqual(presentation.allowedMethods, [.squash, .rebase])
    XCTAssertEqual(presentation.selectedMethod, .rebase)
    XCTAssertTrue(presentation.isSubmissionEnabled)
    XCTAssertTrue(presentation.canDeleteLocalHead)
    XCTAssertTrue(presentation.requiresSwitchForLocalDeletion)
    XCTAssertTrue(presentation.canDeleteRemoteHead)
    XCTAssertEqual(presentation.switchTargets, ["aaa", "main"])
    XCTAssertEqual(presentation.selectedSwitchTarget, "main")

    let queue = try GitHubPullRequestMergeAuthority(
      repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
      mode: .queueRequired(
        method: .squash, capability: .canEnqueue, entry: nil,
        autoMergeRequest: nil))
    let queuePresentation = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: queue, cleanup: cleanup)
    XCTAssertEqual(queuePresentation.allowedMethods, [])
    XCTAssertNil(queuePresentation.selectedMethod)
    XCTAssertEqual(queuePresentation.queueStatusTitle, "Squash · Add to merge queue")
    XCTAssertTrue(queuePresentation.isSubmissionEnabled)
    XCTAssertFalse(queuePresentation.canDeleteLocalHead)
    XCTAssertFalse(queuePresentation.requiresSwitchForLocalDeletion)
    XCTAssertFalse(queuePresentation.canDeleteRemoteHead)

    for capability in [GitHubMergeQueueCapability.unknown, .unavailable] {
      let unavailable = try GitHubPullRequestMergeAuthority(
        repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
        mode: .queueRequired(
          method: .squash, capability: capability, entry: nil,
          autoMergeRequest: nil))
      XCTAssertFalse(
        GitHubProductionWorkflowCoordinator.mergePresentation(
          summary: summary, authority: unavailable, cleanup: cleanup
        ).isSubmissionEnabled)
    }

    let headElsewhere = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: ordinary,
      cleanup: .init(
        localRepositoryID: GitRepositoryID(root: "/repo"),
        bindingLocalHead: localHead, pullRequestLocalHead: localHead,
        pullRequestLocalHeadIsCurrent: false, switchTargets: [:], remoteHead: nil,
        headWorktreeName: "topic-tree"))
    XCTAssertFalse(headElsewhere.canDeleteLocalHead)
    XCTAssertEqual(headElsewhere.localDeletionNote, "Checked out in topic-tree")
    XCTAssertNil(headElsewhere.switchNote)

    let baseElsewhere = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: ordinary,
      cleanup: .init(
        localRepositoryID: GitRepositoryID(root: "/repo"),
        bindingLocalHead: localHead, pullRequestLocalHead: localHead,
        pullRequestLocalHeadIsCurrent: true, switchTargets: ["aaa": alphabeticTarget],
        remoteHead: nil, baseWorktreeName: "main-tree"))
    XCTAssertTrue(baseElsewhere.canDeleteLocalHead)
    XCTAssertNil(baseElsewhere.selectedSwitchTarget)
    XCTAssertEqual(baseElsewhere.switchNote, "main is checked out in main-tree")

    let deletedFork = try mergeSummary(base: base, head: nil, oid: oid)
    let noSwitch = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: localHead, pullRequestLocalHead: localHead,
      pullRequestLocalHeadIsCurrent: true, switchTargets: [:], remoteHead: nil)
    let unavailableCleanup = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: deletedFork, authority: ordinary, cleanup: noSwitch)
    XCTAssertFalse(unavailableCleanup.canDeleteLocalHead)
    XCTAssertEqual(
      unavailableCleanup.localDeletionNote, "Checked out here, with no branch to switch to")
    XCTAssertFalse(unavailableCleanup.canDeleteRemoteHead)
    XCTAssertEqual(unavailableCleanup.switchTargets, [])

    let baseNotATarget = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: ordinary,
      cleanup: .init(
        localRepositoryID: GitRepositoryID(root: "/repo"),
        bindingLocalHead: nil, pullRequestLocalHead: nil,
        pullRequestLocalHeadIsCurrent: false,
        switchTargets: ["aaa": alphabeticTarget], remoteHead: remoteHead))
    XCTAssertNil(baseNotATarget.selectedSwitchTarget)
    XCTAssertEqual(baseNotATarget.localDeletionNote, "No local branch at the pull request head")
    XCTAssertEqual(baseNotATarget.headTitle, "fork/widgets:topic")
    XCTAssertEqual(baseNotATarget.headShortSHA, "aaaaaaa")
    XCTAssertEqual(baseNotATarget.pullRequestNumber, 7)
  }

  func testRemoteCleanupUsesExactSameRepositoryOrForkHeadAuthority() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let oid = try GitObjectID(String(repeating: "a", count: 40))

    let sameRepository = try mergeSummary(
      base: base, head: base, oid: oid, crossRepository: .no)
    let sameRepositoryRemote = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.remoteCleanupHead(summary: sameRepository))
    XCTAssertEqual(
      sameRepositoryRemote,
      try GitHubHeadRefIdentity(
        repositoryID: base, fullRef: "refs/heads/topic", objectID: oid))
    let localHead = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/topic", objectID: oid)
    let sameRepositoryCleanup = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: localHead, pullRequestLocalHead: localHead,
      pullRequestLocalHeadIsCurrent: false, switchTargets: [:],
      remoteHead: sameRepositoryRemote)
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
    XCTAssertTrue(
      GitHubProductionWorkflowCoordinator.mergePresentation(
        summary: sameRepository, authority: authority,
        cleanup: sameRepositoryCleanup
      ).canDeleteRemoteHead)

    let forkSummary = try mergeSummary(
      base: base, head: fork, oid: oid, crossRepository: .yes)
    XCTAssertEqual(
      GitHubProductionWorkflowCoordinator.remoteCleanupHead(summary: forkSummary),
      try GitHubHeadRefIdentity(
        repositoryID: fork, fullRef: "refs/heads/topic", objectID: oid))

    let invalidFork = try mergeSummary(
      base: base, head: base, oid: oid, crossRepository: .yes)
    XCTAssertNil(GitHubProductionWorkflowCoordinator.remoteCleanupHead(summary: invalidFork))
    XCTAssertNil(
      GitHubProductionWorkflowCoordinator.remoteCleanupHead(
        summary: try mergeSummary(
          base: base, head: nil, oid: oid, crossRepository: .unknown)))
  }

  func testMergeCleanupUsesCanonicalRequestedBindingsAndCurrentHeadRules() throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let localHead = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/topic", objectID: oid)
    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/main", objectID: oid)
    let switchRemote = try GitHubMergeSwitchRemote(
      remoteName: "origin", fullRef: "refs/heads/main")
    let remoteHead = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/topic", objectID: oid)
    let cleanup = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: localHead, pullRequestLocalHead: localHead,
      pullRequestLocalHeadIsCurrent: true, switchTargets: ["main": switchTarget],
      switchRemotes: ["main": switchRemote],
      remoteHead: remoteHead)
    let form = GitHubMergePullRequestFormValue(
      method: .squash, deleteLocalHead: true, deleteRemoteHead: true,
      switchTarget: "main")
    let progress = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupProgress(
        form: form, context: cleanup))
    let bindings = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupBindings(
        form: form, progress: progress, context: cleanup))

    XCTAssertEqual(
      progress.requested, [.switchBranch, .deleteLocalHead, .deleteRemoteHead])
    XCTAssertEqual(bindings.localHead, localHead)
    XCTAssertEqual(bindings.switchTarget, switchTarget)
    XCTAssertEqual(bindings.switchRemote, switchRemote)
    XCTAssertEqual(bindings.remoteHead, remoteHead)

    XCTAssertNil(
      GitHubProductionWorkflowCoordinator.mergeCleanupProgress(
        form: GitHubMergePullRequestFormValue(
          method: .squash, deleteLocalHead: true, deleteRemoteHead: false,
          switchTarget: nil),
        context: cleanup))
    XCTAssertNil(
      GitHubProductionWorkflowCoordinator.mergeCleanupProgress(
        form: GitHubMergePullRequestFormValue(
          method: .squash, deleteLocalHead: true, deleteRemoteHead: false,
          switchTarget: "missing"),
        context: cleanup))
  }

  func testMergeCleanupBuildsSwitchLocalAndRemoteBindingsIndependently() throws {
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/main", objectID: oid)
    let remoteHead = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/topic", objectID: oid)
    let detached = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: nil, pullRequestLocalHead: nil,
      pullRequestLocalHeadIsCurrent: false,
      switchTargets: ["main": switchTarget], remoteHead: remoteHead)

    let remoteOnly = GitHubMergePullRequestFormValue(
      method: .squash, deleteLocalHead: false, deleteRemoteHead: true,
      switchTarget: nil)
    let remoteProgress = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupProgress(
        form: remoteOnly, context: detached))
    let remoteBindings = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupBindings(
        form: remoteOnly, progress: remoteProgress, context: detached))
    XCTAssertNil(remoteBindings.localHead)
    XCTAssertNil(remoteBindings.switchTarget)
    XCTAssertEqual(remoteBindings.remoteHead, remoteHead)

    let switchOnly = GitHubMergePullRequestFormValue(
      method: .squash, deleteLocalHead: false, deleteRemoteHead: false,
      switchTarget: "main")
    let switchProgress = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupProgress(
        form: switchOnly, context: detached))
    let switchBindings = try XCTUnwrap(
      GitHubProductionWorkflowCoordinator.mergeCleanupBindings(
        form: switchOnly, progress: switchProgress, context: detached))
    XCTAssertNil(switchBindings.localHead)
    XCTAssertEqual(switchBindings.switchTarget, switchTarget)
    XCTAssertNil(switchBindings.remoteHead)
  }

  func testMergePresentationAlwaysOffersValidSwitchTargets() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let oid = try GitObjectID(String(repeating: "a", count: 40))
    let summary = try mergeSummary(base: base, head: base, oid: oid, crossRepository: .no)
    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/main", objectID: oid)
    let cleanup = GitHubProductionWorkflowCoordinator.MergeCleanupContext(
      localRepositoryID: GitRepositoryID(root: "/repo"),
      bindingLocalHead: nil, pullRequestLocalHead: nil,
      pullRequestLocalHeadIsCurrent: false,
      switchTargets: ["main": switchTarget],
      remoteHead: GitHubProductionWorkflowCoordinator.remoteCleanupHead(summary: summary))
    let authority = try GitHubPullRequestMergeAuthority(
      repositoryID: base, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))

    let presentation = GitHubProductionWorkflowCoordinator.mergePresentation(
      summary: summary, authority: authority, cleanup: cleanup)

    XCTAssertEqual(presentation.switchTargets, ["main"])
    XCTAssertFalse(presentation.canDeleteLocalHead)
    XCTAssertTrue(presentation.canDeleteRemoteHead)
  }

  func testMergeUsesMethodCleanupAndSwitchControls() async throws {
    var requests: [ActionRequest] = []
    var confirmations: [ActionDispatchConfirmation] = []
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, confirmation in
      requests.append(request)
      confirmations.append(confirmation)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentMerge(
        GitHubMergeModalRequest(
          targetID: "merge-target", formID: "merge-form",
          context: githubModalContext(),
          presentation: GitHubMergePullRequestFormPresentation(
            targetTitle: "#7 Exact title", baseTitle: "main", headTitle: "fork:topic",
            allowedMethods: [.mergeCommit, .squash], selectedMethod: .squash,
            canDeleteLocalHead: true, canDeleteRemoteHead: true,
            requiresSwitchForLocalDeletion: true,
            switchTargets: ["aaa", "main", "release"], selectedSwitchTarget: "main")))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    XCTAssertEqual(coordinator.mergeStateForTesting?.selectedMethod, .squash)
    XCTAssertEqual(coordinator.mergeStateForTesting?.switchTarget, "main")
    XCTAssertFalse(coordinator.mergeStateForTesting?.canDeleteLocalHead == true)
    coordinator.mergeStateForTesting?.deleteLocalHead = true
    coordinator.submitForTesting()
    XCTAssertTrue(requests.isEmpty)
    XCTAssertNotNil(coordinator.mergeStateForTesting?.feedback)
    coordinator.mergeStateForTesting?.deleteLocalHead = false
    coordinator.mergeStateForTesting?.deleteRemoteHead = true
    coordinator.mergeStateForTesting?.switchesBranch = true
    XCTAssertTrue(coordinator.mergeStateForTesting?.canDeleteLocalHead == true)
    coordinator.mergeStateForTesting?.switchTarget = "release"
    coordinator.mergeFormDidChange()
    coordinator.mergeStateForTesting?.deleteLocalHead = true
    var cleanupReported = false
    coordinator.afterMergeDismissal(formID: "merge-form") {
      XCTAssertEqual(coordinator.lifecycleEventsForTesting.suffix(2), ["end", "orderOut"])
      cleanupReported = true
    }
    XCTAssertFalse(cleanupReported)
    coordinator.submitForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertTrue(cleanupReported)
    XCTAssertEqual(
      requests,
      [
        ActionRequest(
          id: "github.merge_pull_request",
          payload: [
            "target_id": .string("merge-target"), "form_id": .string("merge-form"),
          ])
      ])
    XCTAssertEqual(confirmations, [.none])
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  private func mergeSummary(
    base: GitHubRepositoryID, head: GitHubRepositoryID?, oid: GitObjectID,
    crossRepository: GitHubCrossRepositoryClassification = .yes
  ) throws -> GitHubPullRequestSummary {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: base, number: 7), title: "Exact",
      state: .open, isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: oid, headRepositoryID: head,
      crossRepository: head == nil ? .unknown : crossRepository,
      mergeability: .mergeable,
      url: URL(string: "https://github.com/acme/widgets/pull/7")!,
      updatedAt: Date(timeIntervalSince1970: 1))
  }

}

@MainActor
func githubModalContext() -> ActionContextSnapshot {
  ActionContextSnapshot(
    focusedWindowID: "window", workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
    repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7))
}

@MainActor
func waitForGitHubModal(
  file: StaticString = #filePath, line: UInt = #line,
  _ predicate: @escaping @MainActor () -> Bool
) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while !predicate(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  _ = try XCTUnwrap(predicate() ? true : nil, "Timed out waiting for GitHub modal", file: file, line: line)
}

@MainActor
private func postGitHubModalMouseEvent(
  _ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow
) {
  guard
    let event = NSEvent.mouseEvent(
      with: type, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1)
  else { return }
  NSApp.postEvent(event, atStart: false)
}

@MainActor
private func postSeparatedGitHubModalClick(at location: NSPoint, in window: NSWindow) {
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
    postGitHubModalMouseEvent(.leftMouseDown, at: location, in: window)
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
    postGitHubModalMouseEvent(.leftMouseUp, at: location, in: window)
  }
}
