import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct TerminalConfigSandwichRendererTests {
   @Test func testRendersLayersInDocumentedOrder() {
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
    #expect(rendered.contents.hasSuffix("env = IBUDO_WORKSPACE_TAB_ID=tab-1\n"))
  }

   @Test func testRuntimeOverridesAlwaysWin() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.custom("background-opacity", "0.8")],
        paneOverrides: [.custom("background-blur", "40")],
        runtimeEnvironment: [:]
      ))

    #expect(rendered.contents.contains("background-opacity = 0\n"))
    #expect(rendered.contents.contains("background-blur = 0\n"))
    XCTAssertEqual(
      rendered.layerNames, ["ibudo_defaults", "ibudo_toml", "pane_overrides", "runtime_overrides"])
  }

   @Test func testSplitsRecursiveGhosttyImportFromIbudoOverrides() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: "/Users/example/.config/ghostty/config",
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [.fontSize(15)],
        paneOverrides: [.custom("cursor-style", "bar")],
        runtimeEnvironment: ["IBUDO_PANE_ID": "pane-1"]
      ))

    #expect(rendered.preRecursiveContents.contains("# ibudo_defaults"))
    #expect(rendered.preRecursiveContents.contains("clipboard-read = deny\n"))
    XCTAssertTrue(
      rendered.preRecursiveContents.contains(
        #"config-file = "/Users/example/.config/ghostty/config""#))
    #expect(!rendered.preRecursiveContents.contains("font-size = 15"))
    #expect(!rendered.preRecursiveContents.contains("background-opacity = 0"))
    #expect(rendered.postRecursiveContents.contains("font-size = 15"))
    #expect(rendered.postRecursiveContents.contains("cursor-style = bar"))
    #expect(rendered.postRecursiveContents.contains("background-opacity = 0"))
    #expect(rendered.postRecursiveContents.contains("env = IBUDO_PANE_ID=pane-1"))
  }

   @Test func testShellIntegrationBooleanRendersAsGhosttyEnumValue() {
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

    #expect(enabled.contents.contains("shell-integration = detect\n"))
    #expect(disabled.contents.contains("shell-integration = none\n"))
    #expect(!enabled.contents.contains("shell-integration = true"))
    #expect(!disabled.contents.contains("shell-integration = false"))
  }

   @Test func testRuntimeEnvironmentFiltersKeysAndValuesIndependently() {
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

    #expect(rendered.contents.contains("env = EMPTY_VALUE=\n"))
    #expect(rendered.contents.contains("env = VALUE_WITH_EQUALS=left=right\n"))
    #expect(!rendered.contents.contains("BAD=KEY"))
    #expect(!rendered.contents.contains("NEWLINE_VALUE"))
    #expect(!rendered.contents.contains("CARRIAGE_RETURN_VALUE"))
    #expect(!rendered.contents.contains("NUL_VALUE"))
  }

   @Test func testQuotedValuesDoNotRenderRawConfigTerminators() {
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

    #expect(!rendered.contents.contains("\nfont-size = 99"))
    #expect(!rendered.contents.contains("\nfont-size = 88"))
    #expect(!rendered.contents.contains("\rwindow-title"))
    #expect(!rendered.contents.contains("\0"))
  }

   @Test func testFingerprintIsStableForEquivalentRenderedContents() {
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

    #expect(first.contents == second.contents)
    #expect(first.fingerprint == second.fingerprint)
  }
}
