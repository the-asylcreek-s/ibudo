import XCTest

final class ConfigurationBoundaryTests: XCTestCase {
  func testIbudoStorageConfigurationFilesDoNotImportUIFrameworks() throws {
    let testsRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let storageRoot =
      testsRoot
      .deletingLastPathComponent()
      .appendingPathComponent("IbudoStorage")
      .appendingPathComponent("Configuration")
    let urls = try FileManager.default.contentsOfDirectory(
      at: storageRoot,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "swift" }

    XCTAssertFalse(urls.isEmpty)
    for url in urls {
      let source = try String(contentsOf: url, encoding: .utf8)
      XCTAssertFalse(source.contains("import SwiftUI"), "\(url.lastPathComponent) imports SwiftUI")
      XCTAssertFalse(source.contains("import AppKit"), "\(url.lastPathComponent) imports AppKit")
    }
  }
}
