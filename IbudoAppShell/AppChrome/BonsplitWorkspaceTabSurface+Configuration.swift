import AppKit
import Bonsplit
import IbudoCore

extension BonsplitWorkspaceTabSurface {
  @MainActor
  static func makeConfiguration() -> BonsplitConfiguration {
    BonsplitConfiguration(
      allowSplits: true,
      allowCloseTabs: false,
      allowCloseLastPane: false,
      allowTabReordering: false,
      allowCrossPaneTabMove: false,
      autoCloseEmptyPanes: true,
      contentViewLifecycle: .keepAllAlive,
      newTabPosition: .current,
      appearance: clearSharedBackdropAppearance()
    )
  }

  /// Re-reads the theme tokens into Bonsplit's chrome colours.
  func applyTheme() {
    controller.configuration.appearance.chromeColors = Self.chromeColors()
  }

  @MainActor
  private static func clearSharedBackdropAppearance() -> BonsplitConfiguration.Appearance {
    var appearance = BonsplitConfiguration.Appearance(
      tabBarHeight: 33,
      tabTitleFontSize: 11,
      tabTitleFontName: uiFontName,
      animationDuration: 0.15,
      enableAnimations: false,
      chromeColors: chromeColors(),
      usesSharedBackdrop: true
    )
    appearance.showSplitButtons = false
    // The top-left pane's tab bar shares the titlebar row with the window controls.
    appearance.tabBarLeadingInset = AppChromeStyle.windowControlsReservedWidth
    return appearance
  }

  /// Bonsplit still falls back to a monospaced face for the system font; slice D fixes that.
  @MainActor
  private static var uiFontName: String? {
    if case .named(let name) = FontState.shared.fonts.ui { name } else { nil }
  }

  @MainActor
  private static func chromeColors() -> BonsplitConfiguration.Appearance.ChromeColors {
    var border = ThemeState.shared.theme.chrome.foreground
    border.alpha = 26  // 10%
    return .init(
      backgroundHex: IbudoTheme.backgroundHex,
      tabBarBackgroundHex: "#00000000",
      splitButtonBackdropHex: "#00000000",
      paneBackgroundHex: "#00000000",
      borderHex: border.hex,
      accentHex: IbudoTheme.selectedTextHex,
      foregroundHex: IbudoTheme.foregroundHex,
      highlightHex: IbudoTheme.accentHex
    )
  }
}
