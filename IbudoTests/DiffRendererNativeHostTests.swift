import XCTest

@testable import IbudoAppShell

@MainActor
final class DiffRendererNativeHostTests: XCTestCase {
  func testFocusRealizationRunsOnlyWhenHostBecomesEligible() {
    let container = DiffRendererHostContainerView()
    var focusCount = 0

    container.updateFocus(isVisible: true, isKeyboardFocused: false) { focusCount += 1 }
    container.updateFocus(isVisible: true, isKeyboardFocused: true) { focusCount += 1 }
    container.updateFocus(isVisible: true, isKeyboardFocused: true) { focusCount += 1 }
    container.layout()

    XCTAssertEqual(focusCount, 1)

    container.updateFocus(isVisible: false, isKeyboardFocused: true) { focusCount += 1 }
    container.updateFocus(isVisible: true, isKeyboardFocused: true) { focusCount += 1 }
    container.layout()

    XCTAssertEqual(focusCount, 2)
  }

  func testInstallingRuntimeNotifiesCurrentAttachmentHandler() {
    let container = DiffRendererHostContainerView()
    var attachmentCount = 0

    container.install(NSView()) {
      attachmentCount += 1
    }

    XCTAssertEqual(attachmentCount, 1)
  }

  func testFocusCoordinatorResolvesItsBoundMainWindow() {
    let coordinator = FocusTransitionCoordinator()
    let window = NSWindow()
    coordinator.bindMainWindow(window)

    XCTAssertEqual(
      coordinator.resolvedWindowID("main-window"),
      String(window.windowNumber)
    )
  }

  func testWebContentTextInputRemainsOwnedByChangesPane() {
    let container = DiffRendererHostContainerView()
    let textInput = NSTextView()
    container.addSubview(textInput)

    XCTAssertTrue(FocusResponderAdapter.isPaneOwnedTextInput(textInput))
    XCTAssertFalse(FocusResponderAdapter.isNativeTextInput(textInput))
  }

  func testRejectedMouseDownIsNotDeliveredAndRetriesOnNextEvent() {
    let container = DiffRendererHostContainerView()
    let authorization = DiffHostFocusAuthorization()
    container.claimPaneFocus = {
      authorization.claims.append(authorization.claims.count + 1)
      return authorization.isAllowed
    }

    XCTAssertFalse(container.acceptMouseDown(eventNumber: 10))
    XCTAssertFalse(container.acceptMouseDown(eventNumber: 10))
    XCTAssertEqual(authorization.claims, [1])

    authorization.isAllowed = true
    XCTAssertTrue(container.acceptMouseDown(eventNumber: 11))
    XCTAssertEqual(authorization.claims, [1, 2])
  }

  func testHiddenHostCannotClaimPaneFocus() {
    let container = DiffRendererHostContainerView()
    var claimCount = 0
    container.claimPaneFocus = {
      claimCount += 1
      return true
    }
    container.isHidden = true

    XCTAssertFalse(container.acceptMouseDown(eventNumber: 1))
    XCTAssertEqual(claimCount, 0)
  }
}

@MainActor
private final class DiffHostFocusAuthorization {
  var claims: [Int] = []
  var isAllowed = false
}
