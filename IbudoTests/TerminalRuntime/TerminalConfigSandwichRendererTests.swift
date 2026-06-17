import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

final class TerminalConfigSandwichRendererTests: XCTestCase {
  func testRendersLayersInDocumentedOrder() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: "/Users/example/.config/ghostty/config",
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [
          .fontFamily("Commit Mono"),
          .fontSize(15),
          .shellIntegration(false),
        ],
        paneOverrides: [.custom("cursor-style", "bar")],
        runtimeEnvironment: [
          "IBUDO_PANE_ID": "pane-1",
          "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        ]
      ))

    XCTAssertLessThan(
      rendered.contents.range(of: "# ibudo defaults")!.lowerBound,
      rendered.contents.range(of: #"config-file = "/Users/example/.config/ghostty/config""#)!
        .lowerBound
    )
    XCTAssertLessThan(
      rendered.contents.range(of: #"config-file = "/Users/example/.config/ghostty/config""#)!
        .lowerBound,
      rendered.contents.range(of: "font-family = \"Commit Mono\"")!.lowerBound
    )
    XCTAssertLessThan(
      rendered.contents.range(of: "font-family = \"Commit Mono\"")!.lowerBound,
      rendered.contents.range(of: "cursor-style = bar")!.lowerBound
    )
    XCTAssertTrue(rendered.contents.hasSuffix("env = IBUDO_WORKSPACE_TAB_ID=tab-1\n"))
  }

  func testRuntimeOverridesAlwaysWin() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.custom("background-opacity", "0.8")],
        paneOverrides: [.custom("background-blur", "40")],
        runtimeEnvironment: [:]
      ))

    XCTAssertTrue(rendered.contents.contains("background-opacity = 0\n"))
    XCTAssertTrue(rendered.contents.contains("background-blur = 0\n"))
    XCTAssertEqual(
      rendered.layerNames, ["ibudo_defaults", "ibudo_toml", "pane_overrides", "runtime_overrides"])
  }

  func testSplitsRecursiveGhosttyImportFromIbudoOverrides() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: "/Users/example/.config/ghostty/config",
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [.fontSize(15)],
        paneOverrides: [.custom("cursor-style", "bar")],
        runtimeEnvironment: ["IBUDO_PANE_ID": "pane-1"]
      ))

    XCTAssertTrue(rendered.preRecursiveContents.contains("# ibudo_defaults"))
    XCTAssertTrue(
      rendered.preRecursiveContents.contains(
        #"config-file = "/Users/example/.config/ghostty/config""#))
    XCTAssertFalse(rendered.preRecursiveContents.contains("font-size = 15"))
    XCTAssertFalse(rendered.preRecursiveContents.contains("background-opacity = 0"))
    XCTAssertTrue(rendered.postRecursiveContents.contains("font-size = 15"))
    XCTAssertTrue(rendered.postRecursiveContents.contains("cursor-style = bar"))
    XCTAssertTrue(rendered.postRecursiveContents.contains("background-opacity = 0"))
    XCTAssertTrue(rendered.postRecursiveContents.contains("env = IBUDO_PANE_ID=pane-1"))
  }

  func testShellIntegrationBooleanRendersAsGhosttyEnumValue() {
    let enabled = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.shellIntegration(true)]
      ))
    let disabled = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.shellIntegration(false)]
      ))

    XCTAssertTrue(enabled.contents.contains("shell-integration = detect\n"))
    XCTAssertTrue(disabled.contents.contains("shell-integration = none\n"))
    XCTAssertFalse(enabled.contents.contains("shell-integration = true"))
    XCTAssertFalse(disabled.contents.contains("shell-integration = false"))
  }

  func testRuntimeEnvironmentFiltersKeysAndValuesIndependently() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [],
        paneOverrides: [],
        runtimeEnvironment: [
          "BAD=KEY": "value",
          "EMPTY_VALUE": "",
          "NEWLINE_VALUE": "first\nsecond",
          "CARRIAGE_RETURN_VALUE": "first\rsecond",
          "NUL_VALUE": "first\0second",
          "VALUE_WITH_EQUALS": "left=right",
        ]
      ))

    XCTAssertTrue(rendered.contents.contains("env = EMPTY_VALUE=\n"))
    XCTAssertTrue(rendered.contents.contains("env = VALUE_WITH_EQUALS=left=right\n"))
    XCTAssertFalse(rendered.contents.contains("BAD=KEY"))
    XCTAssertFalse(rendered.contents.contains("NEWLINE_VALUE"))
    XCTAssertFalse(rendered.contents.contains("CARRIAGE_RETURN_VALUE"))
    XCTAssertFalse(rendered.contents.contains("NUL_VALUE"))
  }

  func testQuotedValuesDoNotRenderRawConfigTerminators() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: "/tmp/base\nfont-size = 99\rwindow-title = bad\0tail",
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [
          .fontFamily("Family\nfont-size = 88\rwindow-title = worse\0tail")
        ],
        paneOverrides: [],
        runtimeEnvironment: [:]
      ))

    XCTAssertFalse(rendered.contents.contains("\nfont-size = 99"))
    XCTAssertFalse(rendered.contents.contains("\nfont-size = 88"))
    XCTAssertFalse(rendered.contents.contains("\rwindow-title"))
    XCTAssertFalse(rendered.contents.contains("\0"))
  }

  func testFingerprintIsStableForEquivalentRenderedContents() {
    let first = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [],
        paneOverrides: [],
        runtimeEnvironment: [
          "B": "2",
          "A": "1",
        ]
      ))
    let second = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [],
        paneOverrides: [],
        runtimeEnvironment: [
          "A": "1",
          "B": "2",
        ]
      ))

    XCTAssertEqual(first.contents, second.contents)
    XCTAssertEqual(first.fingerprint, second.fingerprint)
  }
}
