import Foundation

/// Sizing and spacing constants for the tab bar (following macOS HIG)
enum TabBarMetrics {
    // MARK: - Tab Bar

    static let barHeight: CGFloat = 30
    static let barPadding: CGFloat = 0

    // MARK: - Individual Tabs

    static let tabHeight: CGFloat = 30
    static let tabMinWidth: CGFloat = 48
    static let tabMaxWidth: CGFloat = 220
    static let tabCornerRadius: CGFloat = 0
    static let tabHorizontalPadding: CGFloat = 6
    static let tabSpacing: CGFloat = 0
    static let activeIndicatorHeight: CGFloat = 2
    /// Grouped tabs (`TabStyle.grouped`) fill the row between these insets.
    static let groupedTabHeight: CGFloat = 22
    static let groupPadding: CGFloat = 2
    static let groupInset: CGFloat = 6
    /// Keeps the icon and badge clear of the capsule's curved ends.
    static let groupedTabHorizontalPadding: CGFloat = 14
    /// Leaves about 84pt of title beside the icon.
    static let groupedTabMinWidth: CGFloat = 132
    /// Narrowest a grouped tab's badge gets: its dot and a few characters.
    static let groupedBadgeMinWidth: CGFloat = 48
    static let groupedBadgeMaxWidth: CGFloat = 160
    /// Trailing strip of the last grouped tab that drops a dragged tab at the end of the row.
    static let groupEndDropWidth: CGFloat = 24

    // MARK: - Tab Content

    static let iconSize: CGFloat = 14
    static let titleFontSize: CGFloat = 11
    /// Badge text size relative to the tab title.
    static let badgeFontRatio: CGFloat = 10.0 / 11
    static let closeButtonSize: CGFloat = 16
    static let closeIconSize: CGFloat = 9
    static let dirtyIndicatorSize: CGFloat = 8
    static let contentSpacing: CGFloat = 6

    // MARK: - Drop Indicator

    static let dropIndicatorWidth: CGFloat = 2
    static let dropIndicatorHeight: CGFloat = 20

    // MARK: - Split View

    static let minimumPaneWidth: CGFloat = 100
    static let minimumPaneHeight: CGFloat = 100
    static let dividerThickness: CGFloat = 1

    // MARK: - Animations

    static let selectionDuration: Double = 0.15
    static let closeDuration: Double = 0.2
    static let reorderDuration: Double = 0.3
    static let reorderBounce: Double = 0.15
    static let hoverDuration: Double = 0.1

    // MARK: - Split Animations (120fps via CADisplayLink)

    /// Duration for split entry animation (fast and snappy like Hyprland)
    static let splitAnimationDuration: Double = 0.15
}
