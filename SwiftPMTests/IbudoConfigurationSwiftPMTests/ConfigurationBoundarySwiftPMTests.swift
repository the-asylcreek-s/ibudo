import Foundation
import Testing

@Suite("ConfigurationBoundary")
struct ConfigurationBoundarySwiftPMTests {
  @Test
  func ibudoStorageConfigurationFilesDoNotImportUIFrameworks() throws {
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

    #expect(!urls.isEmpty)
    for url in urls {
      let source = try String(contentsOf: url, encoding: .utf8)
      #expect(!source.contains("import SwiftUI"), "\(url.lastPathComponent) imports SwiftUI")
      #expect(!source.contains("import AppKit"), "\(url.lastPathComponent) imports AppKit")
    }
  }
}
