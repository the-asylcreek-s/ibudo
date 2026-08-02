import Foundation
import IbudoStorage
import Testing

@Suite("ConfigurationBoundary")
struct ConfigurationBoundarySwiftPMTests {
  @Test
  func pullRequestOpenDestinationDefaultsParsesAndRejectsInvalidValues() throws {
    #expect(IbudoConfig.defaults.browser.pullRequestOpenDestination == .systemBrowser)

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-browser-config-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try "[browser]\npull_request_open_destination = \"embedded_browser\"".write(
      to: url, atomically: true, encoding: .utf8)
    let parsed = IbudoConfigLoader().loadConfig(from: url)
    #expect(parsed.config.browser.pullRequestOpenDestination == .embeddedBrowser)
    #expect(parsed.diagnostics.isEmpty)

    try "[browser]\npull_request_open_destination = \"internal\"".write(
      to: url, atomically: true, encoding: .utf8)
    let invalid = IbudoConfigLoader().loadConfig(from: url)
    #expect(invalid.config.browser.pullRequestOpenDestination == .systemBrowser)
    #expect(invalid.state == .defaulted)
    #expect(invalid.diagnostics.count == 1)
    #expect(invalid.diagnostics.first?.domain == .config)
    #expect(invalid.diagnostics.first?.location == "browser.pull_request_open_destination")
  }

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
