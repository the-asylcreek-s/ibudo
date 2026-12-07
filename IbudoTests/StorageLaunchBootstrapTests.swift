import IbudoAppShell
import IbudoDiagnostics
import XCTest

@testable import IbudoDebug
@testable import IbudoStorage

final class StorageLaunchBootstrapTests: XCTestCase {
  func testFailureDetailDoesNotExposeDatabasePath() {
    let error = NSError(
      domain: "GRDB.DatabaseError",
      code: 14,
      userInfo: [
        NSLocalizedDescriptionKey:
          "unable to open /Users/example/Library/Application Support/Ibudo/server.sqlite"
      ]
    )

    let detail = StorageLaunchBootstrap.failureDetail(error)

    XCTAssertEqual(detail, "error_domain=GRDB.DatabaseError error_code=14")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("Application Support"))
  }
}
