import IbudoCommands
import IbudoCore
import SwiftUI

struct WorkspaceSidebarView: View {
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("left sidebar")
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)

        Spacer(minLength: 0)

        Text("workspace")
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(IbudoTheme.accent)
      }
      .frame(height: 34)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      Spacer(minLength: 0)

      Text("persistent workspace\nnavigation region")
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .multilineTextAlignment(.center)

      Spacer(minLength: 0)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .overlay(alignment: .trailing) {
      SeparatorLine(axis: .vertical)
    }
  }
}

struct TitlebarSidebarRegion: View {
  var body: some View {
    Rectangle()
      .fill(AppChromeStyle.chromeFill)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .trailing) {
        SeparatorLine(axis: .vertical)
      }
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }
  }
}

struct TitlebarPathPill: View {
  let activeTabTitle: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "folder.fill")
        .foregroundStyle(IbudoTheme.accent)

      Text("workspace")
        .foregroundStyle(AppChromeStyle.primaryText)

      BreadcrumbDivider()

      Text("tab")
        .foregroundStyle(AppChromeStyle.secondaryText)
        .accessibilityHidden(true)

      BreadcrumbDivider()

      Text(activeTabTitle)
        .foregroundStyle(AppChromeStyle.tertiaryText)
    }
    .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
    .padding(.horizontal, 12)
    .frame(height: AppChromeStyle.controlHeight)
    .background(IbudoTheme.foreground.opacity(0.055))
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
  }
}

struct TitlebarTrailingControls: View {
  var body: some View {
    HStack(spacing: 12) {
      Text("composer")
      Image(systemName: "exclamationmark.triangle")
      Image(systemName: "checkmark.circle")
    }
    .font(AppChromeStyle.labelFont(size: 11, weight: .medium))
    .foregroundStyle(AppChromeStyle.secondaryText)
  }
}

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

struct ContextHeaderView: View {
  let activeTabTitle: String

  var body: some View {
    HStack(spacing: 12) {
      TitlebarPathPill(activeTabTitle: activeTabTitle)

      Spacer(minLength: 0)

      TitlebarTrailingControls()
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .background(AppChromeStyle.chromeFill)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

struct WorkspaceTabStripView: View {
  let model: WorkspaceTabStripModel
  let dispatchAction: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(model.tabs) { tab in
            Button {
              _ = model.selectTab(tab.id, dispatch: dispatchAction)
            } label: {
              Text(tab.title)
                .font(AppChromeStyle.labelFont(size: 12))
                .foregroundStyle(tab.isSelected ? IbudoTheme.foreground : AppChromeStyle.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: AppChromeStyle.controlHeight)
                .background(tab.isSelected ? AppChromeStyle.selectedFill : Color.clear)
                .overlay(
                  RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
                    .stroke(tab.isSelected ? AppChromeStyle.selectedStroke : Color.clear, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
      }

      Button {
        _ = model.createTab(dispatch: dispatchAction)
      } label: {
        Image(systemName: "plus.circle")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(IbudoTheme.accent)
          .frame(width: 28, height: AppChromeStyle.controlHeight)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.trailing, 8)
    }
    .frame(height: AppChromeStyle.tabStripHeight)
    .padding(.vertical, 4)
  }
}

struct PaneCanvasView: View {
  var body: some View {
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
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.bottom, AppChromeStyle.composerHeight)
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
          .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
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
        maxWidth: axis == .vertical ? AppChromeStyle.resizeHandleWidth : .infinity,
        maxHeight: axis == .horizontal ? AppChromeStyle.resizeHandleHeight : .infinity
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
