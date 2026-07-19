import XCTest

@testable import IbudoAppShell

@MainActor
final class DiffRendererNativeHostTests: XCTestCase {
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
