import XCTest

@testable import IbudoStorage

final class DatabasePathResolverTests: XCTestCase {
  func testProductionPathUsesApplicationSupportIbudoFolder() throws {
    let resolver = DatabasePathResolver.production()
    let url = try resolver.databaseURL()

    XCTAssertEqual(url.lastPathComponent, "ibudo.sqlite")
    XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Ibudo")
    XCTAssertTrue(url.path.contains("/Library/Application Support/"))
  }

  func testInjectedPathIsReturnedForTests() throws {
    let expectedURL = URL(fileURLWithPath: "/tmp/ibudo-storage-test.sqlite")
    let resolver = DatabasePathResolver.testing(databaseURL: expectedURL)

    XCTAssertEqual(try resolver.databaseURL(), expectedURL)
  }
}
