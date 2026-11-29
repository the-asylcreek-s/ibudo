import XCTest

final class DuplicateAppLaunchTests: XCTestCase {
  func testMatchesAnotherRunningInstance() {
    XCTAssertTrue(
      DuplicateAppLaunch.isOtherRunningInstance(
        processIdentifier: 2, isTerminated: false, currentProcessIdentifier: 1))
  }

  func testExcludesCurrentProcess() {
    XCTAssertFalse(
      DuplicateAppLaunch.isOtherRunningInstance(
        processIdentifier: 1, isTerminated: false, currentProcessIdentifier: 1))
  }

  func testExcludesTerminatedProcess() {
    XCTAssertFalse(
      DuplicateAppLaunch.isOtherRunningInstance(
        processIdentifier: 2, isTerminated: true, currentProcessIdentifier: 1))
  }
}
