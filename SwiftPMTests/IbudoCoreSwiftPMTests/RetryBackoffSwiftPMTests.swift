import XCTest

@testable import IbudoCore

final class RetryBackoffSwiftPMTests: XCTestCase {
  func testDelayDoublesUpToTheMaximumAndResets() {
    var backoff = RetryBackoff(initial: .seconds(1), maximum: .seconds(30))
    let delays = (0..<8).map { _ in backoff.nextDelay() }
    XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30, 30].map { Duration.seconds($0) })
    backoff.reset()
    XCTAssertEqual(backoff.nextDelay(), .seconds(1))
  }
}
