import AppKit
import IbudoCore
import Observation
import SwiftUI

enum AppChromeStyle {
  @MainActor static var tabStripHeight: CGFloat { statusBarHeight }
  static let composerHeight: CGFloat = 132
  static let composerCompactHeight: CGFloat = composerHeight
  static let composerExpandedHeight: CGFloat = 240
  @MainActor static var statusBarHeight: CGFloat { IbudoTheme.scaled(28) }
  static let resizeHandleWidth: CGFloat = 1
  static let resizeHandleHeight: CGFloat = 1
  static let regionCornerRadius: CGFloat = 5
  static let controlCornerRadius: CGFloat = 4
  static let regionSpacing: CGFloat = 1
  @MainActor static var controlHeight: CGFloat { IbudoTheme.scaled(24) }
  @MainActor static var smallControlHeight: CGFloat { IbudoTheme.scaled(20) }
  /// The glyph size; `iconFont` scales it. Use `toolbarIconSlot` for the frame around it.
  static let toolbarIconSize: CGFloat = 14
  @MainActor static var toolbarIconSlot: CGFloat { IbudoTheme.scaled(toolbarIconSize) }
  static let outerPadding: CGFloat = 0
  @MainActor static var innerPadding: CGFloat { IbudoTheme.scaled(10) }
  static let windowControlsReservedWidth: CGFloat = 78
  static let workspaceTabStripHorizontalPadding: CGFloat = 0
  static let workspaceTabStripVerticalPadding: CGFloat = 0
  @MainActor static var workspaceTabAddButtonWidth: CGFloat { IbudoTheme.scaled(28) }
  static let workspaceTabTitleFontSize: CGFloat = 11
  @MainActor static var workspaceSwitcherIndexWidth: CGFloat { IbudoTheme.scaled(18) }
  @MainActor static var workspaceSwitcherItemSpacing: CGFloat { IbudoTheme.scaled(7) }
  @MainActor static var workspaceSwitcherHorizontalPadding: CGFloat { IbudoTheme.scaled(8) }
  @MainActor static var workspaceSwitcherPopoverWidth: CGFloat { IbudoTheme.scaled(240) }
  @MainActor static var workspaceSwitcherRowHeight: CGFloat { IbudoTheme.scaled(28) }
  static let workspaceTabActiveHairlineHeight: CGFloat = 2
  static let interactiveControlsUsePointingHandCursor = true
  static let rightSidebarMinimumWidth: CGFloat = 320
  static let rightSidebarIdealWidth: CGFloat = 400
  static let rightSidebarMaximumWidthWindowRatio: CGFloat = 0.60

  @MainActor static var windowOverlay: Color { IbudoTheme.foreground.opacity(0.13) }
  @MainActor static var separator: Color { IbudoTheme.foreground.opacity(0.10) }
  static let resizeHandleFill = Color.clear
  @MainActor static var regionFill: Color { IbudoTheme.backgroundSurface }
  @MainActor static var regionRaisedFill: Color { backgroundFill(0.66) }
  @MainActor static var regionSunkenFill: Color { IbudoTheme.backgroundSurface }
  @MainActor static var inspectorFill: Color { backgroundFill(0.84) }
  @MainActor static var chromeFill: Color { backgroundFill(0.70) }
  @MainActor static var activityFill: Color { backgroundFill(0.72) }

  @MainActor private static func backgroundFill(_ strength: Double) -> Color {
    IbudoTheme.background.opacity(strength * IbudoTheme.backgroundOpacity)
  }
  @MainActor static var selectedFill: Color { IbudoTheme.accent.opacity(0.20) }
  @MainActor static var selectedStroke: Color { IbudoTheme.accent.opacity(0.34) }
  @MainActor static var selectedTabFill: Color { IbudoTheme.foreground.opacity(0.075) }
  @MainActor static var selectedTabStroke: Color { IbudoTheme.foreground.opacity(0.22) }
  @MainActor static var selectedText: Color { IbudoTheme.selectedText }
  @MainActor static var unavailableFill: Color { IbudoTheme.foreground.opacity(0.055) }
  @MainActor static var disabledControlFill: Color { IbudoTheme.foreground.opacity(0.035) }
  @MainActor static var primaryText: Color { IbudoTheme.primaryText }
  @MainActor static var secondaryText: Color { IbudoTheme.secondaryText }
  @MainActor static var tertiaryText: Color { IbudoTheme.tertiaryText }
  @MainActor static var chipFill: Color { IbudoTheme.foreground.opacity(0.10) }

  @MainActor static func labelFont(size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  @MainActor static func bodyFont(size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  @MainActor static func titleFont(size: CGFloat = 14, weight: Font.Weight = .semibold) -> Font {
    IbudoTheme.swiftUIFont(size: size, weight: weight)
  }

  static func rightSidebarMaximumWidthBudget(windowWidth: CGFloat) -> CGFloat? {
    guard windowWidth.isFinite, windowWidth > 0 else {
      return nil
    }

    return floor(windowWidth * rightSidebarMaximumWidthWindowRatio)
  }

  static func rightSidebarMaximumWidth(maximumBudget: CGFloat?) -> CGFloat {
    guard let maximumBudget, maximumBudget.isFinite, maximumBudget > 0 else {
      return rightSidebarMinimumWidth
    }

    return max(rightSidebarMinimumWidth, maximumBudget)
  }

  /// Status-bar names fit their text up to a cap; longer names end in "…".
  @MainActor static func statusBarTitleWidth(_ title: String) -> CGFloat {
    let font = IbudoTheme.uiFont(size: workspaceTabTitleFontSize, weight: .medium)
    return ceil(min((title as NSString).size(withAttributes: [.font: font]).width,
      workspaceTabTitleMaxWidth))
  }

  /// A status-bar window item, `<index> <title>`.
  @MainActor static func workspaceTabButtonWidth(index: Int, title: String) -> CGFloat {
    let font = IbudoTheme.uiFont(size: workspaceTabTitleFontSize, weight: .medium)
    let textWidth = ("\(index)" as NSString).size(withAttributes: [.font: font]).width
      + statusBarTitleWidth(title)
    return ceil(textWidth + workspaceTabItemSpacing + workspaceTabItemPadding * 2)
  }

  @MainActor static var workspaceTabTitleMaxWidth: CGFloat { IbudoTheme.scaled(140) }
  @MainActor static var workspaceTabItemSpacing: CGFloat { IbudoTheme.scaled(5) }
  @MainActor static var workspaceTabItemPadding: CGFloat { IbudoTheme.scaled(10) }

  @MainActor static func workspaceTabStripWidth(_ model: WorkspaceTabStripModel) -> CGFloat {
    model.tabs.reduce(0) { $0 + workspaceTabButtonWidth(index: $1.index, title: $1.title) }
  }

  @MainActor
  static func workspaceTabLeadingInset(for window: NSWindow?) -> CGFloat {
    guard
      let window,
      let contentView = window.contentView
    else {
      return windowControlsReservedWidth
    }

    let buttonFrames = [
      window.standardWindowButton(.closeButton),
      window.standardWindowButton(.miniaturizeButton),
      window.standardWindowButton(.zoomButton),
    ].compactMap { button -> CGRect? in
      guard
        let button,
        let superview = button.superview
      else {
        return nil
      }

      let frameInWindow = superview.convert(button.frame, to: nil)
      return contentView.convert(frameInWindow, from: nil)
    }

    guard let maxButtonX = buttonFrames.map(\.maxX).max() else {
      return windowControlsReservedWidth
    }

    return max(windowControlsReservedWidth, ceil(maxButtonX + innerPadding))
  }
}

/// Live copy of `appearance.sidebar_width`. Dragged widths stay in each window's split view.
@MainActor
@Observable
public final class SidebarPreference {
  public static let shared = SidebarPreference()
  public private(set) var width = AppChromeStyle.rightSidebarIdealWidth

  private init() {}

  public func apply(width: Int) {
    if self.width != CGFloat(width) { self.width = CGFloat(width) }
  }
}

struct AppShellRightSidebarSizing: Equatable {
  let minimumWidth: CGFloat
  let idealWidth: CGFloat
  let maximumWidth: CGFloat

  @MainActor
  init(maximumBudget: CGFloat?) {
    minimumWidth = AppChromeStyle.rightSidebarMinimumWidth
    idealWidth = SidebarPreference.shared.width
    maximumWidth = AppChromeStyle.rightSidebarMaximumWidth(maximumBudget: maximumBudget)
  }
}

extension RemoteServerColor {
  public var swiftUIColor: Color {
    Color(.sRGB, red: red, green: green, blue: blue)
  }
}
