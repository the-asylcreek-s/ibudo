import XCTest

final class AppBundleExportTests: XCTestCase {
  func testAppBundleExportsBonsplitTabDragTypes() throws {
    let declarations = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations")
        as? [[String: Any]]
    )
    let identifiers = Set(declarations.compactMap { $0["UTTypeIdentifier"] as? String })

    XCTAssertTrue(identifiers.contains("com.splittabbar.tabitem"))
    XCTAssertTrue(identifiers.contains("com.splittabbar.tabtransfer"))
  }
}
