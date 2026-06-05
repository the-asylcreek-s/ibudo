import SwiftUI

enum AppChromeStyle {
  static let windowMinWidth: CGFloat = 1100
  static let windowMinHeight: CGFloat = 720
  static let workspaceSidebarWidth: CGFloat = 248
  static let contextHeaderHeight: CGFloat = 52
  static let tabStripHeight: CGFloat = 48
  static let composerHeight: CGFloat = 132
  static let statusBarHeight: CGFloat = 28
  static let inspectorWidth: CGFloat = 292
  static let resizeHandleWidth: CGFloat = 1
  static let resizeHandleHeight: CGFloat = 1
  static let regionCornerRadius: CGFloat = 5
  static let controlCornerRadius: CGFloat = 4
  static let regionSpacing: CGFloat = 1
  static let controlHeight: CGFloat = 24
  static let smallControlHeight: CGFloat = 20
  static let toolbarIconSize: CGFloat = 14
  static let outerPadding: CGFloat = 0
  static let innerPadding: CGFloat = 10
  static let workspaceHeaderHorizontalPadding: CGFloat = 16
  static let workspaceHeaderVerticalPadding: CGFloat = 0
  static let workspaceTabStripHorizontalPadding: CGFloat = 0
  static let workspaceTabStripVerticalPadding: CGFloat = 0
  static let workspaceTabMinimumWidth: CGFloat = 100
  static let workspaceHeaderTitleFontSize: CGFloat = 13
  static let workspaceTabTitleFontSize: CGFloat = 13
  static let interactiveControlsUsePointingHandCursor = true

  static let windowOverlay = IbudoTheme.foreground.opacity(0.13)
  static let separator = IbudoTheme.foreground.opacity(0.10)
  static let resizeHandleFill = Color.clear
  static let regionFill = IbudoTheme.background.opacity(0.52)
  static let regionRaisedFill = IbudoTheme.background.opacity(0.66)
  static let regionSunkenFill = IbudoTheme.background.opacity(0.52)
  static let inspectorFill = IbudoTheme.background.opacity(0.84)
  static let chromeFill = IbudoTheme.background.opacity(0.70)
  static let activityFill = IbudoTheme.background.opacity(0.72)
  static let selectedFill = IbudoTheme.accent.opacity(0.20)
  static let selectedStroke = IbudoTheme.accent.opacity(0.34)
  static let selectedTabFill = IbudoTheme.foreground.opacity(0.075)
  static let selectedTabStroke = IbudoTheme.foreground.opacity(0.22)
  static let selectedText = Color(hex: "#FABD2F")
  static let unavailableFill = IbudoTheme.foreground.opacity(0.055)
  static let disabledControlFill = IbudoTheme.foreground.opacity(0.035)
  static let primaryText = IbudoTheme.foreground.opacity(0.90)
  static let secondaryText = IbudoTheme.foreground.opacity(0.62)
  static let tertiaryText = IbudoTheme.foreground.opacity(0.40)

  static func labelFont(size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  static func bodyFont(size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  static func titleFont(size: CGFloat = 14, weight: Font.Weight = .semibold) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }
}
