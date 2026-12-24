import AppKit
import Foundation
import SwiftUI

/// Controls how tab content views are managed when switching between tabs
public enum ContentViewLifecycle: Sendable {
  /// Only the selected tab's content view is rendered. Other tabs' views are
  /// destroyed and recreated when selected. This is memory efficient but loses
  /// view state like scroll position, @State variables, and focus.
  case recreateOnSwitch

  /// All tab content views are kept in the view hierarchy, with non-selected tabs
  /// hidden. This preserves all view state (scroll position, @State, focus, etc.)
  /// at the cost of higher memory usage.
  case keepAllAlive
}

/// Controls the position where new tabs are created
public enum NewTabPosition: Sendable {
  /// Insert the new tab after the currently focused tab,
  /// or at the end if there are no focused tabs.
  case current

  /// Insert the new tab at the end of the tab list.
  case end
}

/// Configuration for the split tab bar appearance and behavior
public struct BonsplitConfiguration: Sendable {

  // MARK: - Behavior

  /// Whether to allow creating splits
  public var allowSplits: Bool

  /// Whether to allow closing tabs
  public var allowCloseTabs: Bool

  /// Whether to allow closing the last pane
  public var allowCloseLastPane: Bool

  /// Whether to allow drag & drop reordering of tabs
  public var allowTabReordering: Bool

  /// Whether to allow moving tabs between panes
  public var allowCrossPaneTabMove: Bool

  /// Whether to automatically close empty panes
  public var autoCloseEmptyPanes: Bool

  /// Controls how tab content views are managed when switching tabs
  public var contentViewLifecycle: ContentViewLifecycle

  /// Controls where new tabs are inserted in the tab list
  public var newTabPosition: NewTabPosition

  // MARK: - Appearance

  /// Tab bar appearance customization
  public var appearance: Appearance

  // MARK: - Presets

  public static let `default` = BonsplitConfiguration()

  public static let singlePane = BonsplitConfiguration(
    allowSplits: false,
    allowCloseLastPane: false
  )

  public static let readOnly = BonsplitConfiguration(
    allowSplits: false,
    allowCloseTabs: false,
    allowTabReordering: false,
    allowCrossPaneTabMove: false
  )

  // MARK: - Initializer

  public init(
    allowSplits: Bool = true,
    allowCloseTabs: Bool = true,
    allowCloseLastPane: Bool = false,
    allowTabReordering: Bool = true,
    allowCrossPaneTabMove: Bool = true,
    autoCloseEmptyPanes: Bool = true,
    contentViewLifecycle: ContentViewLifecycle = .recreateOnSwitch,
    newTabPosition: NewTabPosition = .current,
    appearance: Appearance = .default
  ) {
    self.allowSplits = allowSplits
    self.allowCloseTabs = allowCloseTabs
    self.allowCloseLastPane = allowCloseLastPane
    self.allowTabReordering = allowTabReordering
    self.allowCrossPaneTabMove = allowCrossPaneTabMove
    self.autoCloseEmptyPanes = autoCloseEmptyPanes
    self.contentViewLifecycle = contentViewLifecycle
    self.newTabPosition = newTabPosition
    self.appearance = appearance
  }
}

// MARK: - Appearance Configuration

extension BonsplitConfiguration {
  public struct SplitButtonTooltips: Sendable, Equatable {
    public var newTerminal: String
    public var newBrowser: String
    public var splitRight: String
    public var splitDown: String

    public static let `default` = SplitButtonTooltips()

    public init(
      newTerminal: String = "New Terminal",
      newBrowser: String = "New Browser",
      splitRight: String = "Split Right",
      splitDown: String = "Split Down"
    ) {
      self.newTerminal = newTerminal
      self.newBrowser = newBrowser
      self.splitRight = splitRight
      self.splitDown = splitDown
    }
  }

  public struct Appearance: Sendable {
    public struct ChromeColors: Sendable {
      public var backgroundHex: String?
      public var tabBarBackgroundHex: String?
      public var splitButtonBackdropHex: String?
      public var paneBackgroundHex: String?
      public var borderHex: String?
      /// Accent for selection marks. Falls back to the system accent.
      public var accentHex: String?
      /// Base colour for tab text. Falls back to black or white by background luminance.
      public var foregroundHex: String?
      /// Drop zones and the notification badge. Falls back to the system accent.
      public var highlightHex: String?
      /// Paused progress glyph. Falls back to the system orange.
      public var warningHex: String?
      /// Failed progress glyph. Falls back to the system red.
      public var errorHex: String?
      /// Done glyph. Falls back to the system green.
      public var successHex: String?

      public init(
        backgroundHex: String? = nil,
        tabBarBackgroundHex: String? = nil,
        splitButtonBackdropHex: String? = nil,
        paneBackgroundHex: String? = nil,
        borderHex: String? = nil,
        accentHex: String? = nil,
        foregroundHex: String? = nil,
        highlightHex: String? = nil,
        warningHex: String? = nil,
        errorHex: String? = nil,
        successHex: String? = nil
      ) {
        self.warningHex = warningHex
        self.errorHex = errorHex
        self.successHex = successHex
        self.foregroundHex = foregroundHex
        self.highlightHex = highlightHex
        self.backgroundHex = backgroundHex
        self.tabBarBackgroundHex = tabBarBackgroundHex
        self.splitButtonBackdropHex = splitButtonBackdropHex
        self.paneBackgroundHex = paneBackgroundHex
        self.borderHex = borderHex
        self.accentHex = accentHex
      }
    }

    // MARK: - Tab Bar

    /// Height of the tab bar
    public var tabBarHeight: CGFloat

    // MARK: - Tabs

    /// Minimum width of a tab
    public var tabMinWidth: CGFloat

    /// Maximum width of a tab
    public var tabMaxWidth: CGFloat

    /// Font size for tab titles in the surface tab bar
    public var tabTitleFontSize: CGFloat

    /// Optional font family name for tab titles and tab chrome text. Nil means the system font.
    public var tabTitleFontName: String?

    /// Optional face name of the tab title font's family, like "Italic".
    public var tabTitleFontStyle: String?

    /// Multiplies the tab bar's fixed sizes (icon glyphs and slots, tab and bar height, tab widths,
    /// padding), so the chrome follows a larger tab title font. 1 keeps the designed sizes.
    public var iconScale: CGFloat = 1

    /// Spacing between tabs
    public var tabSpacing: CGFloat

    // MARK: - Split View

    /// Minimum width of a pane
    public var minimumPaneWidth: CGFloat

    /// Minimum height of a pane
    public var minimumPaneHeight: CGFloat

    /// Whether to show split buttons in the tab bar
    public var showSplitButtons: Bool

    public var showContextMenus: Bool

    /// When true, split buttons are only visible on hover
    public var splitButtonsOnHover: Bool

    /// Extra leading inset for the tab bar (e.g. for traffic light buttons when sidebar is collapsed)
    public var tabBarLeadingInset: CGFloat

    public enum TabStyle: Sendable {
      /// Tabs size to their titles, with a line on the selected tab and a hairline under the bar.
      case classic
      /// Tabs share the bar's width; the focused pane's selected tab is a glass pill, the close
      /// button replaces the icon on hover, and tabs part to make room for a drag.
      case grouped
    }

    public var tabStyle: TabStyle = .classic

    /// Tooltip text for the tab bar's right-side action buttons
    public var splitButtonTooltips: SplitButtonTooltips

    // MARK: - Animations

    /// Duration of animations
    public var animationDuration: Double

    /// Whether to enable animations
    public var enableAnimations: Bool

    // MARK: - Theme Overrides

    /// Optional color overrides for tab/pane chrome.
    public var chromeColors: ChromeColors
    public var usesSharedBackdrop: Bool

    /// Draws a grouped (glass) pane's only tab without a pill, centred in the row. Classic bars
    /// ignore it.
    public var soloPaneBlendsWithContent: Bool

    /// How much the panes without focus fade while the layout is split: 0 is off, 1 hides them.
    public var unfocusedPaneDimming: Double = 0

    // MARK: - Presets

    public static let `default` = Appearance()

    public static let compact = Appearance(
      tabBarHeight: 28,
      tabMinWidth: 100,
      tabMaxWidth: 160,
      tabTitleFontSize: 11
    )

    public static let spacious = Appearance(
      tabBarHeight: 38,
      tabMinWidth: 160,
      tabMaxWidth: 280,
      tabTitleFontSize: 11,
      tabSpacing: 2
    )

    // MARK: - Initializer

    public init(
      tabBarHeight: CGFloat = 33,
      tabMinWidth: CGFloat = 140,
      tabMaxWidth: CGFloat = 220,
      tabTitleFontSize: CGFloat = 11,
      tabTitleFontName: String? = nil,
      tabSpacing: CGFloat = 0,
      minimumPaneWidth: CGFloat = 100,
      minimumPaneHeight: CGFloat = 100,
      showSplitButtons: Bool = true,
      showContextMenus: Bool = true,
      splitButtonsOnHover: Bool = false,
      tabBarLeadingInset: CGFloat = 0,
      splitButtonTooltips: SplitButtonTooltips = .default,
      animationDuration: Double = 0.15,
      enableAnimations: Bool = true,
      chromeColors: ChromeColors = .init(),
      usesSharedBackdrop: Bool = false,
      soloPaneBlendsWithContent: Bool = false
    ) {
      self.tabBarHeight = tabBarHeight
      self.tabMinWidth = tabMinWidth
      self.tabMaxWidth = tabMaxWidth
      self.tabTitleFontSize = tabTitleFontSize
      self.tabTitleFontName = tabTitleFontName
      self.tabSpacing = tabSpacing
      self.minimumPaneWidth = minimumPaneWidth
      self.minimumPaneHeight = minimumPaneHeight
      self.showSplitButtons = showSplitButtons
      self.showContextMenus = showContextMenus
      self.splitButtonsOnHover = splitButtonsOnHover
      self.tabBarLeadingInset = tabBarLeadingInset
      self.splitButtonTooltips = splitButtonTooltips
      self.animationDuration = animationDuration
      self.enableAnimations = enableAnimations
      self.chromeColors = chromeColors
      self.usesSharedBackdrop = usesSharedBackdrop
      self.soloPaneBlendsWithContent = soloPaneBlendsWithContent
    }

    /// A tab bar metric at `iconScale`, rounded to half points; the metric itself at 1.
    func scaled(_ metric: CGFloat) -> CGFloat {
      iconScale == 1 ? metric : (metric * iconScale * 2).rounded() / 2
    }

    func tabFont(
      size: CGFloat,
      weight: Font.Weight = .regular,
      fallbackDesign: Font.Design = .default
    ) -> Font {
      if let font = namedTabNSFont(size: size, weight: Self.nsWeight(weight)) {
        return Font(font)
      }
      return .system(size: size, weight: weight, design: fallbackDesign)
    }

    func tabNSFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
      namedTabNSFont(size: size, weight: weight) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// The configured family, or nil when none is set or it is not installed.
    private func namedTabNSFont(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
      guard let fontName = tabTitleFontName else {
        return tabTitleFontStyle == nil
          ? nil
          : styled(.systemFont(ofSize: size, weight: weight), family: ".AppleSystemUIFont", weight: weight)
      }
      return NSFont(
        descriptor: NSFontDescriptor(fontAttributes: [
          .family: fontName, .traits: [NSFontDescriptor.TraitKey.weight: weight],
        ]), size: size
      ).map { styled($0, family: fontName, weight: weight) }
    }

    /// The chosen face replaces regular text. Heavier text keeps its weight and only follows the
    /// face's italic.
    private func styled(_ plain: NSFont, family: String, weight: NSFont.Weight) -> NSFont {
      guard let tabTitleFontStyle,
        let face = NSFont(
          descriptor: NSFontDescriptor(fontAttributes: [.family: family, .face: tabTitleFontStyle]),
          size: plain.pointSize)
      else { return plain }
      if weight == .regular { return face }
      return face.fontDescriptor.symbolicTraits.contains(.italic)
        ? NSFontManager.shared.convert(plain, toHaveTrait: .italicFontMask) : plain
    }

    private static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
      switch weight {
      case .ultraLight: .ultraLight
      case .thin: .thin
      case .light: .light
      case .medium: .medium
      case .semibold: .semibold
      case .bold: .bold
      case .heavy: .heavy
      case .black: .black
      default: .regular
      }
    }
  }
}
