import XCTest

@testable import IbudoCore

final class RetryBackoffSwiftPMTests: XCTestCase {
  func testDelayDoublesUpToTheMaximumAndResets() {
    var backoff = RetryBackoff()
    let delays = (0..<6).map { _ in backoff.nextDelay() }
    XCTAssertEqual(delays, [1, 2, 4, 8, 10, 10].map { Duration.seconds($0) })
    backoff.reset()
    XCTAssertEqual(backoff.nextDelay(), .seconds(1))
  }
}
