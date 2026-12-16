import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SheetFocusRestorerTests: XCTestCase {
  private var window: NSWindow!
  private var focusedPaneIDs: [PaneContentID] = []
  private var restorer: SheetFocusRestorer!
  private var coordinator: FocusTransitionCoordinator!

  override func setUp() async throws {
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    focusedPaneIDs = []
    coordinator = FocusTransitionCoordinator(dispatchPaneFocus: { [weak self] paneID, _ in
      self?.focusedPaneIDs.append(paneID)
      return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    })
    restorer = SheetFocusRestorer(
      window: window, coordinator: coordinator,
      actionContext: { FocusTransitionCoordinatorTests.context(focusedPaneKind: .terminal) })
  }

  override func tearDown() async throws {
    restorer = nil
    coordinator = nil
    window = nil
  }

  func testRestoresCapturedPaneWhenTheSheetLeavesNothingFocused() async {
    post(NSWindow.willBeginSheetNotification)
    post(NSWindow.didEndSheetNotification)
    await drainMainQueue()

    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
  }

  func testLeavesFocusAloneWhenSomethingTookTheKeyboardBack() async {
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
    window.contentView?.addSubview(field)
    post(NSWindow.willBeginSheetNotification)
    XCTAssertTrue(window.makeFirstResponder(field))
    post(NSWindow.didEndSheetNotification)
    await drainMainQueue()

    XCTAssertEqual(focusedPaneIDs, [])
  }

  func testASheetThatFollowsAnotherRestoresOnceAfterTheLastEnds() async {
    post(NSWindow.willBeginSheetNotification)
    post(NSWindow.didEndSheetNotification)
    post(NSWindow.willBeginSheetNotification)
    await drainMainQueue()
    XCTAssertEqual(focusedPaneIDs, [])

    post(NSWindow.didEndSheetNotification)
    await drainMainQueue()
    XCTAssertEqual(focusedPaneIDs, ["pane-1"])
  }

  func testAForwardedWorkspaceTakesFocusInsteadOfTheLocalClaim() async {
    var forwardedFocuses = 0
    restorer = SheetFocusRestorer(
      window: window, coordinator: coordinator,
      actionContext: { FocusTransitionCoordinatorTests.context(focusedPaneKind: .terminal) },
      focusForwardedWorkspace: {
        forwardedFocuses += 1
        return true
      })
    post(NSWindow.willBeginSheetNotification)
    post(NSWindow.didEndSheetNotification)
    await drainMainQueue()

    XCTAssertEqual(forwardedFocuses, 1)
    XCTAssertEqual(focusedPaneIDs, [])
  }

  private func post(_ name: Notification.Name) {
    NotificationCenter.default.post(name: name, object: window)
  }

  private func drainMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}
