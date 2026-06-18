import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

struct RegionLabel: View {
  let title: String
  let detail: String?
  var iconName: String?

  var body: some View {
    HStack(spacing: 8) {
      if let iconName {
        Image(systemName: iconName)
          .foregroundStyle(IbudoTheme.accent)
      }

      Text(title)
        .foregroundStyle(AppChromeStyle.secondaryText)

      Spacer(minLength: 0)

      if let detail {
        Text(detail)
          .foregroundStyle(IbudoTheme.accent)
      }
    }
    .font(AppChromeStyle.labelFont(size: 11, weight: .medium))
  }
}

struct WorkspaceTabStripView: View {
  let model: WorkspaceTabStripModel
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let leadingInset: CGFloat

  init(
    model: WorkspaceTabStripModel,
    dispatchAction: @escaping (ActionRequest) -> ActionDispatchResult,
    leadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
    self.leadingInset = leadingInset
  }

  var body: some View {
    HStack(spacing: 0) {
      Color.clear
        .frame(width: leadingInset)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          ForEach(model.tabs) { tab in
            WorkspaceTabButton(
              tab: tab,
              isOnlyTab: model.tabs.count == 1,
              selectTab: {
                _ = model.selectTab(
                  tab.id,
                  dispatch: dispatchAction
                )
              },
              closeTab: {
                _ = model.closeTab(
                  tab.id,
                  dispatch: dispatchAction
                )
              }
            )
          }
        }
        .padding(
          .trailing,
          AppChromeStyle.workspaceTabStripHorizontalPadding
        )
        .padding(
          .vertical,
          AppChromeStyle.workspaceTabStripVerticalPadding
        )
      }

      Button {
        _ = model.createTab(dispatch: dispatchAction)
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 16))
          .foregroundStyle(IbudoTheme.accent)
          .frame(
            width: AppChromeStyle.workspaceTabAddButtonWidth,
            height: AppChromeStyle.tabStripHeight
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .pointingHandCursor()
    }
    .frame(height: AppChromeStyle.tabStripHeight)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct WorkspaceTabButton: View {
  let tab: WorkspaceTabStripItem
  let isOnlyTab: Bool
  let selectTab: () -> Void
  let closeTab: () -> Void
  @State private var isHovered = false

  var body: some View {
    let chrome = WorkspaceTabChromeDescriptor(isSelected: tab.isSelected)
    let closeChrome = WorkspaceTabCloseChromeDescriptor(
      isHovered: isHovered,
      isOnlyTab: isOnlyTab
    )
    let width = AppChromeStyle.workspaceTabButtonWidth(
      title: tab.title,
      reservesCloseSlot: closeChrome.reservesSlot
    )

    ZStack(alignment: .leading) {
      Button(action: selectTab) {
        Text(tab.title)
          .font(
            AppChromeStyle.labelFont(
              size: AppChromeStyle.workspaceTabTitleFontSize
            )
          )
          .foregroundStyle(
            tab.isSelected
              ? AppChromeStyle.selectedText
              : AppChromeStyle.secondaryText
          )
          .lineLimit(1)
          .padding(.horizontal, closeChrome.reservesSlot ? 26 : 8)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      }
      .buttonStyle(.plain)
      .contentShape(Rectangle())
      .pointingHandCursor()

      if closeChrome.reservesSlot {
        if closeChrome.showsSymbol {
          Button(action: closeTab) {
            Image(systemName: "xmark")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(width: 14, height: 14)
              .contentShape(Rectangle())
              .padding(.horizontal, 8)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close \(tab.title)")
        } else {
          Color.clear
            .frame(width: 14, height: 14)
        }
      }
    }
    .frame(
      width: width
    )
    .frame(height: AppChromeStyle.tabStripHeight)
    .background(
      chrome.hasBackground
        ? AppChromeStyle.selectedTabFill
        : Color.clear
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .pointingHandCursor()
  }
}

private struct PointingHandCursorModifier: ViewModifier {
  func body(content: Content) -> some View {
    content.onHover { isHovering in
      guard AppChromeStyle.interactiveControlsUsePointingHandCursor else {
        return
      }
      if isHovering {
        NSCursor.pointingHand.push()
      } else {
        NSCursor.pop()
      }
    }
  }
}

extension View {
  fileprivate func pointingHandCursor() -> some View {
    modifier(PointingHandCursorModifier())
  }
}

struct PaneCanvasView: View {
  let surface: BonsplitWorkspaceTabSurface?
  let reservesComposerSpace: Bool

  init(
    surface: BonsplitWorkspaceTabSurface? = nil,
    reservesComposerSpace: Bool = true
  ) {
    self.surface = surface
    self.reservesComposerSpace = reservesComposerSpace
  }

  var body: some View {
    Group {
      if let surface {
        BonsplitPaneLayoutView(surface: surface)
      } else {
        VStack(spacing: 8) {
          Image(systemName: "square.grid.3x3.fill")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(IbudoTheme.accent)

          Text("main body")
            .font(AppChromeStyle.titleFont(size: 13))
            .foregroundStyle(AppChromeStyle.secondaryText)

          Text("pane/split region only")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 520)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(
      .bottom,
      reservesComposerSpace ? AppChromeStyle.composerHeight : 0
    )
    .background(AppChromeStyle.regionSunkenFill)
  }
}

struct RightSidebarView: View {
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "sidebar.right")
          .font(
            .system(
              size: AppChromeStyle.toolbarIconSize,
              weight: .medium
            )
          )
          .foregroundStyle(AppChromeStyle.secondaryText)

        Text("Inspector")
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)

        Spacer(minLength: 0)

        Text("slides in")
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(IbudoTheme.accent)
      }
      .frame(height: 34)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      Spacer(minLength: 0)

      Text("contextual tool region")
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .multilineTextAlignment(.center)

      Spacer(minLength: 0)
    }
    .background(AppChromeStyle.inspectorFill)
  }
}

struct ComposerDrawerView: View {
  let state: ComposerEmptyState

  var body: some View {
    VStack(spacing: 0) {
      ResizeHandle(axis: .horizontal)

      HStack {
        Text("bottom composer panel")
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)

        Spacer(minLength: 0)

        Text("slides up")
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(IbudoTheme.accent)
      }
      .frame(height: 34)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      Spacer(minLength: 0)

      Text("input region, hidden until opened")
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.tertiaryText)

      Spacer(minLength: 0)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
    .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: -8)
  }
}

struct StatusBarView: View {
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor

  var body: some View {
    HStack(spacing: 10) {
      Text("activity strip")
        .font(AppChromeStyle.labelFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)

      Text("always visible")
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.tertiaryText)

      Spacer(minLength: 0)
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .frame(height: AppChromeStyle.statusBarHeight)
    .background(AppChromeStyle.activityFill)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

struct BreadcrumbDivider: View {
  var body: some View {
    Image(systemName: "chevron.right")
      .font(.system(size: 8, weight: .bold))
      .foregroundStyle(AppChromeStyle.tertiaryText)
  }
}

enum ResizeHandleAxis {
  case horizontal
  case vertical
}

struct ResizeHandle: View {
  let axis: ResizeHandleAxis

  var body: some View {
    Rectangle()
      .fill(AppChromeStyle.separator)
      .frame(
        maxWidth: axis == .vertical
          ? AppChromeStyle.resizeHandleWidth : .infinity,
        maxHeight: axis == .horizontal
          ? AppChromeStyle.resizeHandleHeight : .infinity
      )
  }
}

enum SeparatorAxis {
  case horizontal
  case vertical
}

struct SeparatorLine: View {
  let axis: SeparatorAxis

  var body: some View {
    Rectangle()
      .fill(AppChromeStyle.separator)
      .frame(
        maxWidth: axis == .vertical ? 1 : .infinity,
        maxHeight: axis == .horizontal ? 1 : .infinity
      )
  }
}
