import IbudoDiagnostics
import XCTest

@testable import IbudoDebug
@testable import IbudoAppShell
@testable import IbudoStorage

final class ConfigurationLaunchBootstrapTests: XCTestCase {
  func testBootstrapRecordsLoadedLifecycleEvent() throws {
    let recorder = InMemoryLifecycleRecorder()

    ConfigurationLaunchBootstrap.bootstrap(
      load: { self.bootstrapResult(diagnostics: []) },
      recorder: recorder
    )

    XCTAssertEqual(
      recorder.events,
      [.configurationBootstrapLoaded("config=loaded keymap=loaded diagnostics=0 created=0")])
  }

  func testBootstrapRecordsWarningLifecycleEventForDiagnostics() throws {
    let recorder = InMemoryLifecycleRecorder()

    ConfigurationLaunchBootstrap.bootstrap(
      load: { self.bootstrapResult(diagnostics: [self.diagnostic()]) },
      recorder: recorder
    )

    XCTAssertEqual(
      recorder.events,
      [
        .configurationBootstrapLoaded("config=loaded keymap=loaded diagnostics=1 created=0"),
        .configurationBootstrapWarning("config:error=1"),
      ]
    )
  }

  func testBootstrapRecordsWarningLifecycleEventForFailure() {
    let recorder = InMemoryLifecycleRecorder()

    ConfigurationLaunchBootstrap.bootstrap(
      load: {
        throw NSError(domain: "com.example.config failure", code: 7)
      },
      recorder: recorder
    )

    XCTAssertEqual(
      recorder.events,
      [.configurationBootstrapWarning("error_domain=com.example.config_failure error_code=7")]
    )
  }

  func testBootstrapLifecycleRecorderWritesStartupTrace() throws {
    let sink = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { sink.enqueue($0) })
    let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

    ConfigurationLaunchBootstrap.bootstrap(
      load: { self.bootstrapResult(diagnostics: []) },
      recorder: recorder
    )

    XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
    XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.configuration.bootstrap.loaded") })
  }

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

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
