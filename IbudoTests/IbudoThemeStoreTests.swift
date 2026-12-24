import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class IbudoThemeStoreTests: XCTestCase {
  private var originalApplicationAppearance: NSAppearance?

  private static var loud: ThemeDefinition {
    var theme = ThemeDefinition.gruvboxDark
    theme.id = "loud"
    theme.name = "Loud"
    theme.chrome.background = ThemeColor(hex: "#2a0030")!
    theme.chrome.foreground = ThemeColor(hex: "#ffffff")!
    theme.chrome.selectedText = ThemeColor(hex: "#ffea00")!
    theme.terminal.palette[9] = ThemeColor(hex: "#ff1744")!
    return theme
  }

  private static var light: ThemeDefinition {
    var theme = loud
    theme.id = "light"
    theme.appearance = .light
    return theme
  }

  override func setUp() {
    super.setUp()
    _ = NSApplication.shared
    originalApplicationAppearance = NSApp.appearance
    ThemeState.shared.apply(.gruvboxDark)
  }

  override func tearDown() {
    ThemeState.shared.apply(.gruvboxDark)
    NSApp.appearance = originalApplicationAppearance
    super.tearDown()
  }

  func testTokensReflectAppliedTheme() {
    ThemeState.shared.apply(Self.loud)

    XCTAssertEqual(IbudoTheme.nsBackground, NSColor(ThemeColor(hex: "#2a0030")!))
    XCTAssertEqual(IbudoTheme.backgroundHex, "#2a0030")
    XCTAssertEqual(IbudoTheme.paletteHex(at: 9), "#ff1744")
    XCTAssertEqual(IbudoTheme.paletteHex(at: 1), "#cc241d")
    XCTAssertEqual(
      NSColor(AppChromeStyle.separator).usingColorSpace(.sRGB)?.redComponent ?? -1, 1,
      accuracy: 0.001)
  }

  func testRenderedMarkdownCacheReparsesAfterThemeChange() {
    var parseCount = 0
    let cache = FilePreviewRenderedMarkdownContentCache { markdown, _ in
      parseCount += 1
      return FilePreviewRenderedMarkdownContent(markdown: markdown)
    }

    _ = cache.content(for: "# Title")
    ThemeState.shared.apply(Self.loud)
    _ = cache.content(for: "# Title")

    XCTAssertEqual(parseCount, 2)
  }

  /// An edited theme file keeps its id and may have no syntax rules; its palette still colours code.
  func testPaletteChangeUnderSameIDBumpsSyntaxRevision() {
    let before = ThemeState.shared.syntaxRevision
    var theme = ThemeDefinition.gruvboxDark
    theme.terminal.palette[9] = ThemeColor(hex: "#123456")!

    ThemeState.shared.apply(theme)

    XCTAssertEqual(ThemeState.shared.syntaxRevision, before + 1)
  }

  func testApplicationAppearanceFollowsTheme() {
    ThemeState.shared.apply(Self.light)
    XCTAssertEqual(NSApp.appearance?.name, .aqua)

    ThemeState.shared.apply(Self.loud)
    XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
  }

  func testLiveBonsplitSurfaceUpdatesChromeColors() {
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(
          id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
      ],
      applySnapshot: { _ in .applied("tab-1") })
    let colors = { surface.controller.configuration.appearance.chromeColors }
    XCTAssertEqual(colors().backgroundHex, "#1d2021")
    XCTAssertEqual(colors().borderHex, "#ebdbb21a")

    ThemeState.shared.apply(Self.loud)

    XCTAssertEqual(colors().backgroundHex, "#2a0030")
    XCTAssertEqual(colors().borderHex, "#ffffff1a")
    XCTAssertEqual(colors().accentHex, "#ffea00")
    XCTAssertEqual(colors().foregroundHex, "#ffffff")
    XCTAssertEqual(colors().highlightHex, IbudoTheme.accentHex)
  }

  func testLiveBonsplitSurfaceFollowsPaneTabsPreference() {
    let preference = PaneTabsPreference.shared
    let original = (preference.isGlass, preference.unfocusedDimming)
    defer { preference.apply(glass: original.0, unfocusedDimming: original.1) }
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(
          id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
      ],
      applySnapshot: { _ in .applied("tab-1") })

    preference.apply(glass: original.0, unfocusedDimming: 0.3)

    XCTAssertEqual(surface.controller.configuration.appearance.unfocusedPaneDimming, 0.3)
  }

  func testThemeTintedControlsAreRefreshedOnThemeChange() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let container = NSView()
    let field = ThemeTextField(labelWithString: "")
    field.role = .secondary
    let button = ThemeTintedButton(title: "", target: nil, action: nil)
    button.role = .error
    container.addSubview(field)
    container.addSubview(button)
    window.contentView = container
    defer { window.close() }
    let fieldBefore = field.textColor
    let buttonBefore = button.contentTintColor

    var theme = Self.loud
    theme.chrome.error = ThemeColor(hex: "#00ff00")!
    ThemeState.shared.apply(theme)

    XCTAssertNotEqual(field.textColor, fieldBefore)
    XCTAssertEqual(field.textColor, NSColor(IbudoTheme.secondaryText))
    XCTAssertEqual(button.contentTintColor, IbudoTheme.nsError)
    XCTAssertNotEqual(button.contentTintColor, buttonBefore)
  }

  func testThemeRefreshingViewIsRefreshedInEveryWindow() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let container = NSView()
    let probe = ProbeView()
    container.addSubview(probe)
    window.contentView = container
    defer { window.close() }

    ThemeState.shared.apply(Self.loud)

    XCTAssertEqual(probe.refreshCount, 1)
  }

  func testApplyingTheSameThemeDoesNotRefresh() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let probe = ProbeView()
    window.contentView = probe
    defer { window.close() }

    ThemeState.shared.apply(.gruvboxDark)

    XCTAssertEqual(probe.refreshCount, 0)
  }
}

@MainActor
private final class ProbeView: NSView, ThemeRefreshing {
  private(set) var refreshCount = 0

  func refreshTheme() { refreshCount += 1 }
}
