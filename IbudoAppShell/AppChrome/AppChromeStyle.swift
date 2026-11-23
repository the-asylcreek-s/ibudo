import AppKit
import SwiftUI

enum AppChromeStyle {
  static let tabStripHeight: CGFloat = 32
  static let composerHeight: CGFloat = 132
  static let composerCompactHeight: CGFloat = composerHeight
  static let composerExpandedHeight: CGFloat = 240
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
  static let windowControlsReservedWidth: CGFloat = 78
  static let workspaceTabStripHorizontalPadding: CGFloat = 0
  static let workspaceTabStripVerticalPadding: CGFloat = 0
  static let workspaceTabMinimumWidth: CGFloat = 100
  static let workspaceTabAddButtonWidth: CGFloat = 52
  static let workspaceTabTitleFontSize: CGFloat = 13
  static let workspaceSwitcherMinimumWidth: CGFloat = 118
  static let workspaceSwitcherMaximumWidth: CGFloat = 224
  static let workspaceSwitcherIndexWidth: CGFloat = 18
  static let workspaceSwitcherChevronWidth: CGFloat = 12
  static let workspaceSwitcherStatusDotSize: CGFloat = 6
  static let workspaceSwitcherItemSpacing: CGFloat = 7
  static let workspaceSwitcherHorizontalPadding: CGFloat = 8
  static let workspaceSwitcherPopoverWidth: CGFloat = 240
  static let workspaceSwitcherRowHeight: CGFloat = 28
  static let workspaceTabActiveHairlineHeight: CGFloat = 2
  static let interactiveControlsUsePointingHandCursor = true
  static let rightSidebarMinimumWidth: CGFloat = 400
  static let rightSidebarIdealWidth: CGFloat = 400
  static let rightSidebarMaximumWidthWindowRatio: CGFloat = 0.60

  static let windowOverlay = IbudoTheme.foreground.opacity(0.13)
  static let separator = IbudoTheme.foreground.opacity(0.10)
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
  static let selectedFill = IbudoTheme.accent.opacity(0.20)
  static let selectedStroke = IbudoTheme.accent.opacity(0.34)
  static let selectedTabFill = IbudoTheme.foreground.opacity(0.075)
  static let selectedTabStroke = IbudoTheme.foreground.opacity(0.22)
  static let selectedText = IbudoTheme.selectedText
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

  static func workspaceTabButtonWidth(title: String, reservesCloseSlot: Bool) -> CGFloat {
    let titleWidth = (title as NSString).size(
      withAttributes: [
        .font: IbudoTheme.uiFont(
          size: workspaceTabTitleFontSize,
          weight: .medium
        )
      ]
    ).width
    let horizontalPadding: CGFloat = reservesCloseSlot ? 52 : 16

    return max(workspaceTabMinimumWidth, ceil(titleWidth + horizontalPadding))
  }

  static func workspaceSwitcherButtonWidth(model: WorkspaceSwitcherModel) -> CGFloat {
    guard let selectedItem = model.selectedItem else {
      return workspaceSwitcherButtonWidth(title: "Workspace", includesIndex: false)
    }

    let serverName = model.selectedSection.id == model.local.id ? nil : model.selectedSection.name
    return workspaceSwitcherButtonWidth(
      title: selectedItem.name, includesIndex: true, serverName: serverName
    )
  }

  static func workspaceSwitcherButtonWidth(
    title: String, includesIndex: Bool, serverName: String? = nil
  ) -> CGFloat {
    let serverWidth =
      serverName.map {
        workspaceSwitcherTextWidth($0) + workspaceSwitcherStatusDotSize + 2
          * workspaceSwitcherItemSpacing
      } ?? 0
    let indexWidth = includesIndex ? workspaceSwitcherIndexWidth : 0
    let indexSpacing = includesIndex ? workspaceSwitcherItemSpacing : 0
    let fixedWidth =
      (workspaceSwitcherHorizontalPadding * 2)
      + indexWidth
      + indexSpacing
      + workspaceSwitcherItemSpacing
      + workspaceSwitcherChevronWidth
    let desiredWidth = ceil(workspaceSwitcherTextWidth(title) + serverWidth + fixedWidth)

    return min(
      workspaceSwitcherMaximumWidth,
      max(workspaceSwitcherMinimumWidth, desiredWidth)
    )
  }

  private static func workspaceSwitcherTextWidth(_ title: String) -> CGFloat {
    (title as NSString).size(
      withAttributes: [
        .font: IbudoTheme.uiFont(
          size: 12,
          weight: .medium
        )
      ]
    ).width

  }

  static func titlebarAccessoryWidth(
    workspaceSwitcherModel: WorkspaceSwitcherModel = .placeholder,
    workspaceTabStripModel: WorkspaceTabStripModel,
    maximumWidth: CGFloat
  ) -> CGFloat {
    let reservesCloseSlot = workspaceTabStripModel.tabs.count > 1
    let tabWidth = workspaceTabStripModel.tabs.reduce(CGFloat(0)) { width, tab in
      width
        + workspaceTabButtonWidth(
          title: tab.title,
          reservesCloseSlot: reservesCloseSlot
        )
    }
    let contentWidth =
      workspaceSwitcherButtonWidth(model: workspaceSwitcherModel)
      + tabWidth
      + workspaceTabAddButtonWidth

    return min(contentWidth, maximumWidth)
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

struct AppShellRightSidebarSizing: Equatable {
  let minimumWidth: CGFloat
  let idealWidth: CGFloat
  let maximumWidth: CGFloat

  init(maximumBudget: CGFloat?) {
    minimumWidth = AppChromeStyle.rightSidebarMinimumWidth
    idealWidth = AppChromeStyle.rightSidebarIdealWidth
    maximumWidth = AppChromeStyle.rightSidebarMaximumWidth(maximumBudget: maximumBudget)
  }
}
