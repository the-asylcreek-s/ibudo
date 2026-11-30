import AppKit
import Bonsplit

extension BonsplitWorkspaceTabSurface {
  static let configuration = BonsplitConfiguration(
    allowSplits: true,
    allowCloseTabs: false,
    allowCloseLastPane: false,
    allowTabReordering: false,
    allowCrossPaneTabMove: false,
    autoCloseEmptyPanes: true,
    contentViewLifecycle: .keepAllAlive,
    newTabPosition: .current,
    appearance: BonsplitWorkspaceTabSurface.clearSharedBackdropAppearance
  )

  private static let clearSharedBackdropAppearance: BonsplitConfiguration.Appearance = {
    var appearance = BonsplitConfiguration.Appearance(
      tabBarHeight: 33,
      tabTitleFontSize: 11,
      tabTitleFontName: IbudoTheme.uiFontName,
      animationDuration: 0.15,
      enableAnimations: false,
      chromeColors: .init(
        backgroundHex: IbudoTheme.backgroundHex,
        tabBarBackgroundHex: "#00000000",
        splitButtonBackdropHex: "#00000000",
        paneBackgroundHex: "#00000000",
        borderHex: IbudoTheme.nsForeground.withAlphaComponent(0.10).hexString(includeAlpha: true),
        accentHex: IbudoTheme.selectedTextHex
      ),
      usesSharedBackdrop: true
    )
    appearance.showSplitButtons = false
    appearance.showContextMenus = false
    // The top-left pane's tab bar shares the titlebar row with the window controls.
    appearance.tabBarLeadingInset = AppChromeStyle.windowControlsReservedWidth
    return appearance
  }()
}

extension NSColor {
  fileprivate func hexString(includeAlpha: Bool) -> String {
    let color = usingColorSpace(.sRGB) ?? self
    let red = Int(round(color.redComponent * 255))
    let green = Int(round(color.greenComponent * 255))
    let blue = Int(round(color.blueComponent * 255))
    let alpha = Int(round(color.alphaComponent * 255))

    if includeAlpha {
      return String(format: "#%02X%02X%02X%02X", red, green, blue, alpha)
    }
    return String(format: "#%02X%02X%02X", red, green, blue)
  }
}
