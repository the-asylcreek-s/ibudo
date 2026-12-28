import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalConfirmationHostedAppTests: XCTestCase {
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

  func testRefusedCheckoutKeepsConfirmationAndGrowsWithItsReason() async throws {
    var dispatchCount = 0
    let reason = """
      error: Your local changes to the following files would be overwritten by checkout:
      \tone.md
      \ttwo.md
      \tthree.md
      \tfour.md
      \tfive.md
      \tsix.md
      \tseven.md
      \teight.md
      Please commit your changes or stash them before you switch branches.
      Aborting
      """
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      dispatchCount += 1
      return .unavailable(
        ActionUnavailable(reason: reason, diagnosticCode: "github_checkout_not_applied"))
    })
    let task = Task {
      await coordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.checkout_pull_request", targetID: "checkout-target",
          context: githubModalContext(),
          prompt: ActionConfirmationPrompt(
            id: "checkout", title: "Check Out Pull Request", message: "Check out #7.",
            destructive: true)))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    let height = try XCTUnwrap(coordinator.windowForTesting).frame.height
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.confirmationStateForTesting?.feedback != nil }
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    XCTAssertEqual(
      coordinator.confirmationStateForTesting?.feedback,
      reason + "\nClose this dialog and reopen the action before trying again.")
    try await waitForGitHubModal { (coordinator.windowForTesting?.frame.height ?? 0) > height }
    XCTAssertTrue(coordinator.confirmationStateForTesting?.isTerminal == true)
    coordinator.submitForTesting()
    await Task.yield()
    XCTAssertEqual(dispatchCount, 1)
    coordinator.cancelForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .cancelled)
    coordinator.shutdown()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testAResultTheSheetCannotShowIsReported() async throws {
    var isValid = true
    var couldShow: [Bool] = []
    let coordinator = GitHubModalCoordinator(
      dispatch: { _, _, _ in
        couldShow.append(GitBellRun.sheetShowsFailure())
        isValid = false
        couldShow.append(GitBellRun.sheetShowsFailure())
        return .unavailable(
          ActionUnavailable(
            reason: "The local branch was kept.",
            diagnosticCode: "github_merge_cleanup_incomplete"))
      }, isValid: { _, _ in isValid })
    let task = Task {
      await coordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.checkout_pull_request", targetID: "checkout-target",
          context: githubModalContext(),
          prompt: ActionConfirmationPrompt(
            id: "checkout", title: "Check Out Pull Request", message: "Check out #7.",
            destructive: true)))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    var reported: [String] = []
    let presenter = GestureFailurePresenter { title, message in reported += [title, message] }
    GestureFailurePresenter.$override.withValue(presenter) { coordinator.submitForTesting() }

    let outcome = await task.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertEqual(couldShow, [true, false])
    try await waitForGitHubModal { !reported.isEmpty }
    XCTAssertEqual(
      reported, ["Merge completed with cleanup issues", "The local branch was kept."])
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  func testFocusOriginRejectsTabReassignmentAndWindowReplacement() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
    let responder = NSView(frame: .zero)
    window.contentView?.addSubview(responder)
    window.makeKeyAndOrderFront(nil)
    _ = window.makeFirstResponder(responder)
    let windowID = String(window.windowNumber)
    let original = ActionContextSnapshot(
      focusedWindowID: windowID,
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-a", index: 0, title: "A"),
      repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7))
    var live = original
    AppShellRouteContextProvider.registerActionContext(for: window) { live }
    let origin = GitPanelFocusOrigin(
      window: window, responder: responder, context: original)
    XCTAssertTrue(origin.isValid(for: original))

    live = ActionContextSnapshot(
      focusedWindowID: windowID,
      workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
      workspaceTab: WorkspaceTabContext(id: "tab-b", index: 1, title: "B"),
      repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7))
    XCTAssertFalse(origin.isValid(for: original))

    window.close()
    let replacement = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
    replacement.makeKeyAndOrderFront(nil)
    XCTAssertFalse(origin.isValid(for: original))
    replacement.close()
    HostedAppKitFixtureLifetimePool.retain(window)
    HostedAppKitFixtureLifetimePool.retain(replacement)
  }

  func testConfirmationDispatchesOneUseBindingAndRestoresValidOriginFocus() async throws {
    GitHubModalCoordinator.beginSheetForTesting = nil
    GitHubModalCoordinator.endSheetForTesting = nil
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.titled], backing: .buffered, defer: false)
    let responder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(responder)
    originWindow.makeKeyAndOrderFront(nil)
    _ = originWindow.makeFirstResponder(responder)
    var confirmations: [ActionDispatchConfirmation] = []
    let coordinator = GitHubModalCoordinator(dispatch: { request, _, confirmation in
      confirmations.append(confirmation)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    })
    let task = Task {
      await coordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.close_pull_request", targetID: "close-target",
          context: githubModalContext(),
          prompt: ActionConfirmationPrompt(
            id: "one-use", title: "Close Pull Request", message: "Close #7.",
            destructive: true)),
        origin: GitPanelFocusOrigin(window: originWindow, responder: responder))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.submitForTesting()
    let outcome = await task.value
    XCTAssertEqual(outcome, .succeeded)
    XCTAssertEqual(confirmations, [.confirmed("one-use")])
    XCTAssertTrue(originWindow.firstResponder === responder)
    coordinator.shutdown()
    originWindow.close()
    HostedAppKitFixtureLifetimePool.retain(coordinator)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
  }
}
