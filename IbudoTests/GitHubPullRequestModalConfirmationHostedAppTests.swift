import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitHubPullRequestModalConfirmationHostedAppTests: XCTestCase {
  func testFocusOriginCentersPresentationOverOriginWindow() {
    let originWindow = NSWindow(
      contentRect: NSRect(x: 300, y: 200, width: 800, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    let responder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(responder)
    originWindow.makeKeyAndOrderFront(nil)
    let origin = GitPanelFocusOrigin(window: originWindow, responder: responder)
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)

    XCTAssertTrue(origin.centerForPresentation(panel))
    XCTAssertEqual(panel.frame.midX, originWindow.frame.midX, accuracy: 0.5)
    XCTAssertEqual(panel.frame.midY, originWindow.frame.midY, accuracy: 0.5)

    panel.close()
    originWindow.close()
    HostedAppKitFixtureLifetimePool.retain(panel)
    HostedAppKitFixtureLifetimePool.retain(originWindow)
  }

  func testCloseNotAppliedRetainsConfirmationAndShowsFeedback() async throws {
    var dispatchCount = 0
    let coordinator = GitHubModalCoordinator(dispatch: { _, _, _ in
      dispatchCount += 1
      return .unavailable(
        ActionUnavailable(
          reason: "The pull request close was not applied.",
          diagnosticCode: "github_close_not_applied"))
    })
    let task = Task {
      await coordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: "github.close_pull_request", targetID: "close-target",
          context: githubModalContext(),
          prompt: ActionConfirmationPrompt(
            id: "close", title: "Close Pull Request", message: "Close #7.",
            destructive: true)))
    }
    try await waitForGitHubModal { coordinator.windowForTesting?.isVisible == true }
    coordinator.submitForTesting()
    try await waitForGitHubModal { coordinator.confirmationStateForTesting?.feedback != nil }
    XCTAssertTrue(coordinator.windowForTesting?.isVisible == true)
    XCTAssertEqual(
      coordinator.confirmationStateForTesting?.feedback,
      "The pull request close was not applied. "
        + "Close this dialog and reopen the action before trying again.")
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
