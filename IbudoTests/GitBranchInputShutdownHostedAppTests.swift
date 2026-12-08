import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoDebug

@MainActor
final class GitBranchInputShutdownHostedAppTests: XCTestCase {
  private static var pendingSheetEnd: (@MainActor () -> Void)?

  override func setUp() async throws {
    try await super.setUp()
    GitBranchInputModalCoordinator.beginSheetForTesting = { _, panel, completion in
      Self.pendingSheetEnd = completion
      panel.orderFront(nil)
    }
    GitBranchInputModalCoordinator.endSheetForTesting = { _, panel in
      panel.orderOut(nil)
      let completion = Self.pendingSheetEnd
      Self.pendingSheetEnd = nil
      completion?()
    }
  }

  override func tearDown() async throws {
    GitBranchInputModalCoordinator.beginSheetForTesting = nil
    GitBranchInputModalCoordinator.endSheetForTesting = nil
    Self.pendingSheetEnd = nil
    try await super.tearDown()
  }

  func testShutdownInvalidatesModalAndCompletesCapturedFocusExactlyOnce() async throws {
    _ = NSApplication.shared
    let context = ActionContextSnapshot(focusedWindowID: "shutdown-window")
    var focusCompletionCount = 0
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { _ in
        XCTFail("The captured completion owns shutdown focus")
      }
    )
    let task = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"),
            currentFullRefName: "refs/heads/main",
            proposedName: "main"
          ),
          context: context,
          origin: .palette
        ),
        focusCompletion: {
          focusCompletionCount += 1
        }
      )
    }

    try await waitUntil { coordinator.windowForTesting?.isVisible == true }
    coordinator.shutdown()
    coordinator.shutdown()

    let outcome = await task.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertEqual(focusCompletionCount, 1)
    XCTAssertNil(coordinator.requestForTesting)
    XCTAssertNil(coordinator.windowForTesting)
    XCTAssertNil(coordinator.inputForTesting)
    HostedAppKitFixtureLifetimePool.retain(coordinator)
  }

  private func waitUntil(
    _ predicate: @escaping @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !predicate(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(predicate())
  }
}
