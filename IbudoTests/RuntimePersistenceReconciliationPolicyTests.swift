import XCTest

final class RuntimePersistenceReconciliationPolicyTests: XCTestCase {
  func testPaneTitleActionsReconcileSidebarContext() {
    XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains("pane.clear_title"))
    XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains("pane.rename"))
  }
}
