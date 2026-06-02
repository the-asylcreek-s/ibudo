import SwiftUI

struct AppShellView: View {
    private let sidebarModes = RightSidebarModeDescriptor.defaultModes
    private let activeSidebarMode = RightSidebarModeDescriptor.defaultMode
    private let composerState = ComposerEmptyState.noTerminalTarget

    var body: some View {
        HStack(spacing: AppChromeStyle.regionSpacing) {
            WorkspaceSidebarView()
                .frame(width: AppChromeStyle.workspaceSidebarWidth)

            VStack(spacing: AppChromeStyle.regionSpacing) {
                ContextHeaderView()
                    .frame(height: AppChromeStyle.contextHeaderHeight)

                WorkspaceTabStripView()
                    .frame(height: AppChromeStyle.tabStripHeight)

                PaneCanvasView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                ComposerDrawerView(state: composerState)
                    .frame(height: AppChromeStyle.composerHeight)

                StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
                    .frame(height: AppChromeStyle.statusBarHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            RightSidebarView(modes: sidebarModes, activeMode: activeSidebarMode)
                .frame(
                    minWidth: activeSidebarMode.minimumWidth,
                    idealWidth: activeSidebarMode.defaultWidth,
                    maxWidth: activeSidebarMode.maximumWidth
                )
        }
        .padding(AppChromeStyle.outerPadding)
        .foregroundStyle(IbudoTheme.foreground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
