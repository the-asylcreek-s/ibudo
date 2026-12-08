import XCTest

@MainActor
final class RuntimeLaunchBootstrapTests: XCTestCase {
  override func setUp() {
    super.setUp()
    FileWatchRefreshCoordinator.defaultThrottleForTesting = .milliseconds(15)
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = .milliseconds(10)
  }

  override func tearDown() {
    FileWatchRefreshCoordinator.defaultThrottleForTesting = nil
    FileSearchRuntimeStore.defaultWatchRebuildMinimumCooldownForTesting = nil
    super.tearDown()
  }
}
