import AppKit
import Bonsplit
import IbudoCore

/// `appearance.pane_tabs` and `appearance.unfocused_split_dimming`, read by every workspace tab
/// surface when it applies its theme.
@MainActor
public final class PaneTabsPreference {
  public static let shared = PaneTabsPreference()
  public private(set) var isGlass = true
  public private(set) var unfocusedDimming = 0.6

  private init() {}

  public func apply(glass: Bool, unfocusedDimming: Double) {
    guard isGlass != glass || self.unfocusedDimming != unfocusedDimming else { return }
    isGlass = glass
    self.unfocusedDimming = unfocusedDimming
    AppAppearanceState.refreshNativeAppearance()
  }

  var tabStyle: BonsplitConfiguration.Appearance.TabStyle { isGlass ? .grouped : .classic }
}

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

  /// Re-reads the theme and font tokens into Bonsplit's chrome.
  func applyTheme() {
    var appearance = controller.configuration.appearance
    appearance.chromeColors = Self.chromeColors()
    appearance.tabStyle = PaneTabsPreference.shared.tabStyle
    appearance.unfocusedPaneDimming = PaneTabsPreference.shared.unfocusedDimming
    Self.applyFonts(to: &appearance)
    controller.configuration.appearance = appearance
  }

  /// The tab title font follows the interface font, style and size. Icons and their slots scale with it.
  @MainActor
  private static func applyFonts(to appearance: inout BonsplitConfiguration.Appearance) {
    let fonts = FontState.shared.fonts
    appearance.tabTitleFontName = if case .named(let name) = fonts.ui { name } else { nil }
    appearance.tabTitleFontStyle = fonts.uiStyle
    appearance.tabTitleFontSize = fonts.scaledUI(11)
    appearance.iconScale = fonts.uiScale
  }

  @MainActor
  private static func clearSharedBackdropAppearance() -> BonsplitConfiguration.Appearance {
    var appearance = BonsplitConfiguration.Appearance(
      tabBarHeight: 33,
      tabTitleFontSize: 11,
      animationDuration: ChromeMotion.sidebarDuration,
      enableAnimations: !ChromeMotion.reducesMotion,
      chromeColors: chromeColors(),
      usesSharedBackdrop: true,
      soloPaneBlendsWithContent: true
    )
    applyFonts(to: &appearance)
    appearance.showSplitButtons = false
    appearance.unfocusedPaneDimming = PaneTabsPreference.shared.unfocusedDimming
    appearance.tabStyle = PaneTabsPreference.shared.tabStyle
    // The top-left pane's tab bar shares the titlebar row with the window controls.
    appearance.tabBarLeadingInset = AppChromeStyle.windowControlsReservedWidth
    return appearance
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
      highlightHex: IbudoTheme.accentHex,
      warningHex: IbudoTheme.warningHex,
      errorHex: IbudoTheme.errorHex,
      successHex: IbudoTheme.successHex
    )
  }
}
