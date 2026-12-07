import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug
@testable import IbudoStorage

final class ConfigurationLaunchBootstrapTests: XCTestCase {
  func testSummaryDetailDoesNotExposeConfigPaths() throws {
    let root = URL(fileURLWithPath: "/Users/example/.config/ibudo", isDirectory: true)
    let result = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [.config, .keymap],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )

    let detail = ConfigurationLaunchBootstrap.summaryDetail(result)

    XCTAssertEqual(detail, "config=loaded keymap=loaded diagnostics=0 created=2")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains(".config"))
  }

  func testDiagnosticDetailDoesNotExposeConfigPaths() {
    let diagnostic = ConfigurationDiagnostic(
      domain: .config,
      severity: .error,
      recovery: .needsUserAction,
      sourcePath: "/Users/example/.config/ibudo/config.toml",
      location: "appearance.background_opacity",
      summary: "Invalid value"
    )

    let detail = ConfigurationLaunchBootstrap.diagnosticDetail([diagnostic])

    XCTAssertEqual(detail, "config:error=1")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("background_opacity"))
  }

  private func bootstrapResult(diagnostics: [ConfigurationDiagnostic])
    -> ConfigurationBootstrapResult
  {
    let root = URL(fileURLWithPath: "/Users/example/.config/ibudo", isDirectory: true)
    return ConfigurationBootstrapResult(
      config: .defaults,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: diagnostics
    )
  }

  private func diagnostic() -> ConfigurationDiagnostic {
    ConfigurationDiagnostic(
      domain: .config,
      severity: .error,
      recovery: .needsUserAction,
      sourcePath: "/Users/example/.config/ibudo/config.toml",
      location: "appearance.background_opacity",
      summary: "Invalid value"
    )
  }
}
