import Foundation
import IbudoCore
import IbudoWebAssets
import Testing

@Suite("VSCodeThemeMapper")
struct VSCodeThemeMapperSwiftPMTests {
  private func bundled(_ name: String) throws -> ThemeDefinition {
    let directory = try #require(IbudoWebAssets.bundledThemesDirectory)
    return try VSCodeThemeMapper.definition(
      id: "bundled:\(name)", fileURL: directory.appendingPathComponent("\(name).json"),
      within: directory)
  }

  /// Maps `files[path]` (an in-memory file system), so no disk is touched.
  private func map(
    _ files: [String: String], root: String = "/themes/root.json",
    uiTheme: ThemeDefinition.Appearance? = nil
  ) throws -> ThemeDefinition {
    try VSCodeThemeMapper.definition(
      id: "test", fileURL: URL(fileURLWithPath: root), within: URL(fileURLWithPath: "/themes"),
      uiTheme: uiTheme,
      read: { url in
        guard let text = files[url.path] else { throw CocoaError(.fileReadNoSuchFile) }
        return Data(text.utf8)
      })
  }

  private func hex(_ color: ThemeColor?) -> String? { color?.hex }

  @Test
  func mapsGruvboxDarkHard() throws {
    let theme = try bundled("gruvbox-dark-hard")
    #expect(theme.id == "bundled:gruvbox-dark-hard")
    #expect(theme.name == "Gruvbox Dark Hard")
    #expect(theme.appearance == .dark)
    #expect(theme.chrome.background.hex == "#1d2021")
    #expect(theme.chrome.foreground.hex == "#ebdbb2")
    #expect(theme.chrome.accent.hex == "#83a598")
    #expect(theme.chrome.selectedText.hex == "#8ec07c")
    #expect(theme.chrome.error.hex == "#cc241d")
    #expect(theme.chrome.warning.hex == "#d79921")
    #expect(theme.chrome.success.hex == "#98971a")
    #expect(theme.terminal.palette.count == 16)
    #expect(hex(theme.terminal.palette[0]) == "#3c3836")
    #expect(hex(theme.terminal.palette[12]) == "#83a598")
    #expect(hex(theme.terminal.palette[15]) == "#ebdbb2")
    #expect(theme.terminal.background?.hex == "#1d2021")
    #expect(!theme.syntax.isEmpty)
  }

  @Test
  func mapsGruvboxLightHard() throws {
    let theme = try bundled("gruvbox-light-hard")
    #expect(theme.appearance == .light)
    #expect(theme.chrome.background.hex == "#f9f5d7")
    #expect(theme.chrome.foreground.hex == "#3c3836")
    #expect(theme.chrome.accent.hex == "#076678")
    #expect(theme.terminal.palette.count == 16)
    #expect(hex(theme.terminal.palette[0]) == "#ebdbb2")
    #expect(hex(theme.terminal.palette[15]) == "#3c3836")
  }

  @Test
  func accentFallsBackFromLinkToButtonToFocusBorder() throws {
    func accent(_ colors: String) throws -> String {
      try map([
        "/themes/root.json":
          ##"{"colors": {"editor.background": "#000000", "editor.foreground": "#ffffff", \##(colors)}}"##
      ])
      .chrome.accent.hex
    }
    // 50% blue button over black.
    #expect(
      try accent(##""button.background": "#0000ff80", "focusBorder": "#00ff00""##) == "#000080")
    #expect(try accent(##""focusBorder": "#00ff00""##) == "#00ff00")
    #expect(
      try accent(##""textLink.foreground": "#ff0000", "button.background": "#0000ff""##)
        == "#ff0000")
  }

  @Test
  func themeWithoutAnsiKeysHasEmptyPalette() throws {
    let theme = try map([
      "/themes/root.json":
        ##"{"colors": {"editor.background": "#101010", "editor.foreground": "#eeeeee"}}"##
    ])
    #expect(theme.terminal.palette.isEmpty)
    #expect(theme.terminal.background?.hex == "#101010")
    #expect(theme.chrome.error.hex == "#cc241d")
  }

  /// Status colours come from the theme's own ANSI colours before the fixed fallbacks.
  @Test
  func statusColoursFallBackToTerminalAnsi() throws {
    let theme = try map([
      "/themes/root.json": ##"""
      {"colors": {"editor.background": "#101010", "editor.foreground": "#eeeeee",
        "terminal.ansiRed": "#aa0000", "terminal.ansiYellow": "#aaaa00",
        "terminal.ansiGreen": "#00aa00", "terminal.ansiBrightYellow": "#ffff55"}}
      """##
    ])
    #expect(theme.chrome.error.hex == "#aa0000")
    #expect(theme.chrome.warning.hex == "#aaaa00")
    #expect(theme.chrome.success.hex == "#00aa00")
    #expect(theme.chrome.selectedText.hex == "#ffff55")
  }

  @Test
  func mapsTokenColorScopeShapesAndFontStyles() throws {
    let theme = try map([
      "/themes/root.json": ##"""
      {"colors": {"editor.background": "#000000", "editor.foreground": "#ffffff"},
       "tokenColors": [
         {"scope": "a, b", "settings": {"foreground": "#ff0000"}},
         {"settings": {"foreground": "#00ff00"}},
         {"scope": "c", "settings": {"fontStyle": "italic"}},
         {"scope": "d", "settings": {"fontStyle": ""}},
         {"scope": ["e", 1], "settings": {"foreground": "#0000ff"}},
         {"scope": [1], "settings": {"foreground": "#0000ff"}},
         {"scope": 7, "settings": {"foreground": "#0000ff"}}
       ]}
      """##
    ])
    #expect(theme.syntax.map(\.scopes) == [["a", "b"], [], ["c"], ["d"], ["e"]])
    #expect(theme.syntax.map(\.fontStyle) == [nil, nil, "italic", "", nil])
  }

  @Test
  func acceptsCommentsAndTrailingCommas() throws {
    let theme = try map([
      "/themes/root.json": """
      {
        // a comment
        "name": "Jsonc",
        "colors": {
          "editor.background": "#101010", /* inline */
          "editor.foreground": "#eeeeee",
        },
        "tokenColors": [
          { "scope": "comment", "settings": { "foreground": "#888888", }, },
        ],
      }
      """
    ])
    #expect(theme.name == "Jsonc")
    #expect(theme.syntax.first?.scopes == ["comment"])
  }

  @Test
  func includeChildOverridesColorsAndAppendsTokenColors() throws {
    let theme = try map([
      "/themes/root.json": """
      {"include": "./parent.json", "name": "Child",
       "colors": {"editor.foreground": "#222222"},
       "tokenColors": [{"scope": "string", "settings": {"foreground": "#00ff00"}}]}
      """,
      "/themes/parent.json": """
      {"name": "Parent", "type": "light",
       "colors": {"editor.background": "#ffffff", "editor.foreground": "#111111"},
       "tokenColors": [{"scope": "comment", "settings": {"foreground": "#888888"}}]}
      """,
    ])
    #expect(theme.name == "Child")
    #expect(theme.appearance == .light)
    #expect(theme.chrome.background.hex == "#ffffff")
    #expect(theme.chrome.foreground.hex == "#222222")
    #expect(theme.syntax.map(\.scopes) == [["comment"], ["string"]])
  }

  @Test
  func includeCycleThrows() {
    let files = [
      "/themes/root.json": ##"{"include": "./other.json"}"##,
      "/themes/other.json": ##"{"include": "./root.json"}"##,
    ]
    #expect(throws: ThemeError.includeCycle) { try map(files) }
  }

  @Test
  func includeChainBeyondDepthLimitThrows() {
    var files = ["/themes/root.json": ##"{"include": "./t1.json"}"##]
    for index in 1..<12 {
      files["/themes/t\(index).json"] = ##"{"include": "./t\##(index + 1).json"}"##
    }
    #expect(throws: ThemeError.includeDepthExceeded) { try map(files) }
  }

  @Test
  func includeInsideRootMayUseParentSegments() throws {
    let theme = try map([
      "/themes/sub/root.json": ##"{"include": "../shared/base.json"}"##,
      "/themes/shared/base.json":
        ##"{"colors": {"editor.background": "#101010", "editor.foreground": "#eeeeee"}}"##,
    ], root: "/themes/sub/root.json")
    #expect(theme.chrome.background.hex == "#101010")
  }

  @Test(arguments: [
    "../outside.json", "/etc/passwd", "./a/../../b.json", "~/x.json", "a\\b.json",
    "https://evil.com/x.json", "//evil.com/x.json", "",
  ])
  func includeOutsideRootIsRejectedWithoutReading(include: String) {
    var read: [String] = []
    #expect(throws: ThemeError.includeOutsideRoot) {
      try VSCodeThemeMapper.definition(
        id: "test", fileURL: URL(fileURLWithPath: "/themes/root.json"),
        within: URL(fileURLWithPath: "/themes"),
        read: { url in
          read.append(url.path)
          return Data(#"{"include": "\#(include.replacingOccurrences(of: "\\", with: "\\\\"))"}"#.utf8)
        })
    }
    #expect(read == ["/themes/root.json"])
  }

  @Test
  func rootFileOutsideRootIsRejected() {
    #expect(throws: ThemeError.includeOutsideRoot) {
      try VSCodeThemeMapper.definition(
        id: "test", fileURL: URL(fileURLWithPath: "/elsewhere/root.json"),
        within: URL(fileURLWithPath: "/themes"), read: { _ in Data() })
    }
  }

  @Test
  func missingEditorBackgroundThrows() {
    #expect(throws: ThemeError.missingRequiredColor("editor.background")) {
      try map(["/themes/root.json": ##"{"colors": {"editor.foreground": "#ffffff"}}"##])
    }
  }

  @Test
  func tokenColorsPathIsUnsupported() {
    #expect(throws: ThemeError.unsupportedTokenColors) {
      try map([
        "/themes/root.json":
          ##"{"tokenColors": "./theme.tmTheme", "colors": {"editor.background": "#000000"}}"##
      ])
    }
  }

  @Test
  func unreadableAndInvalidFilesThrowTypedErrors() {
    #expect(throws: ThemeError.notFound) { try map([:]) }
    #expect(throws: ThemeError.invalidJSON) { try map(["/themes/root.json": "not json"]) }
    #expect(throws: ThemeError.invalidJSON) { try map(["/themes/root.json": "[1, 2]"]) }
  }

  @Test
  func translucentColorsAreCompositedOverEditorBackground() throws {
    let theme = try map([
      "/themes/root.json": """
      {"colors": {"editor.background": "#000000", "editor.foreground": "#ffffff",
                  "terminal.ansiRed": "#ff000080"},
       "tokenColors": [{"scope": "string", "settings": {"foreground": "#ffffff80"}}]}
      """
    ])
    #expect(hex(theme.terminal.palette[1]) == "#800000")
    #expect(theme.syntax.first?.foreground?.hex == "#808080")
  }

  @Test
  func appearanceComesFromTypeThenUITheme() throws {
    // The background is dark, so any light answer proves the declared value won.
    func appearance(
      type: String?, uiTheme: ThemeDefinition.Appearance? = nil
    ) throws -> ThemeDefinition.Appearance {
      let typeKey = type.map { ##""type": "\##($0)", "## } ?? ""
      let json =
        ##"{\##(typeKey)"colors": {"editor.background": "#101010", "editor.foreground": "#eeeeee"}}"##
      return try map(["/themes/root.json": json], uiTheme: uiTheme).appearance
    }
    #expect(try appearance(type: "light") == .light)
    #expect(try appearance(type: "hcLight") == .light)
    #expect(try appearance(type: nil, uiTheme: .light) == .light)
    #expect(try appearance(type: "dark", uiTheme: .light) == .dark)
  }

  @Test
  func appearanceFallsBackToBackgroundLuminance() throws {
    func appearance(background: String) throws -> ThemeDefinition.Appearance {
      try map([
        "/themes/root.json":
          ##"{"colors": {"editor.background": "\##(background)", "editor.foreground": "#808080"}}"##
      ]).appearance
    }
    #expect(try appearance(background: "#fafafa") == .light)
    #expect(try appearance(background: "#1d2021") == .dark)
  }
}
