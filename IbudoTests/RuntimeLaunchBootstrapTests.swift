import XCTest

@MainActor
final class RuntimeLaunchBootstrapTests: XCTestCase {
  override func setUp() {
    super.setUp()
    FileWatchRefreshCoordinator.defaultThrottleForTesting = .milliseconds(15)
  }

  override func tearDown() {
    FileWatchRefreshCoordinator.defaultThrottleForTesting = nil
    super.tearDown()
  }
}
