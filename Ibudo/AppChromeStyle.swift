import SwiftUI

enum AppChromeStyle {
    static let windowMinWidth: CGFloat = 1100
    static let windowMinHeight: CGFloat = 720
    static let workspaceSidebarWidth: CGFloat = 168
    static let contextHeaderHeight: CGFloat = 46
    static let tabStripHeight: CGFloat = 38
    static let composerHeight: CGFloat = 116
    static let statusBarHeight: CGFloat = 28
    static let regionCornerRadius: CGFloat = 6
    static let regionSpacing: CGFloat = 1
    static let controlHeight: CGFloat = 26
    static let toolbarIconSize: CGFloat = 14
    static let outerPadding: CGFloat = 10
    static let innerPadding: CGFloat = 12

    static let windowOverlay = IbudoTheme.foreground.opacity(0.10)
    static let regionFill = IbudoTheme.background.opacity(0.52)
    static let regionRaisedFill = IbudoTheme.background.opacity(0.68)
    static let selectedFill = IbudoTheme.accent.opacity(0.20)
    static let unavailableFill = IbudoTheme.foreground.opacity(0.055)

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
