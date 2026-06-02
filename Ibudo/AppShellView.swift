import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  private let composerState = ComposerEmptyState.noTerminalTarget
  @State private var inspectorPresented = true

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        TitlebarSidebarRegion()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        ContextHeaderView()
      }
      .frame(height: AppChromeStyle.contextHeaderHeight)

      HStack(spacing: 0) {
        WorkspaceSidebarView()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        CenterShellView(
          composerState: composerState
        )
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
        .frame(height: AppChromeStyle.statusBarHeight)
    }
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea(.container, edges: .top)
    .inspector(isPresented: $inspectorPresented) {
      RightSidebarView(modes: sidebarModes, activeMode: activeSidebarMode)
        .inspectorColumnWidth(
          min: activeModeMinimumWidth,
          ideal: activeModeDefaultWidth,
          max: activeModeMaximumWidth
        )
    }
  }

  private var activeModeMinimumWidth: CGFloat {
    activeSidebarMode.minimumWidth
  }

  private var activeModeDefaultWidth: CGFloat {
    activeSidebarMode.defaultWidth
  }

  private var activeModeMaximumWidth: CGFloat {
    activeSidebarMode.maximumWidth
  }
}

struct CenterShellView: View {
  let composerState: ComposerEmptyState

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        WorkspaceTabStripView()
          .frame(height: AppChromeStyle.tabStripHeight)

        PaneCanvasView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      ComposerDrawerView(state: composerState)
        .frame(height: AppChromeStyle.composerHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
