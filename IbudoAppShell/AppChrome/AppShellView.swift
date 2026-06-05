import IbudoCommands
import IbudoCore
import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerState = ComposerEmptyState.noTerminalTarget
  private let workspaceTabModel: WorkspaceTabStripModel
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let currentActionContext: () -> ActionContextSnapshot
  @State private var inspectorPresented = true
  @State private var activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  private let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.workspaceTabModel = .placeholder
    self.dispatchWorkspaceTabAction = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab action dispatch is not available.",
          diagnosticCode: "workspace_tab_dispatch_unavailable"
        ))
    }
    self.currentActionContext = { ActionContextSnapshot() }
    self.commandPaletteController = commandPaletteController
  }

  init(
    workspaceTabModel: WorkspaceTabStripModel,
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult,
    currentActionContext: @escaping () -> ActionContextSnapshot,
    commandPaletteController: CommandPaletteController? = nil
  ) {
    self.workspaceTabModel = workspaceTabModel
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.currentActionContext = currentActionContext
    self.commandPaletteController = commandPaletteController
  }

  var body: some View {
    ZStack(alignment: .top) {
      shell

      if let commandPaletteController {
        CommandPaletteOverlay(controller: commandPaletteController)
      }
    }
  }

  private var shell: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        TitlebarSidebarRegion()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        ContextHeaderView(activeTabTitle: workspaceTabModel.selectedTabTitle)
      }
      .frame(height: AppChromeStyle.contextHeaderHeight)

      HStack(spacing: 0) {
        WorkspaceSidebarView()
          .frame(width: AppChromeStyle.workspaceSidebarWidth)

        ResizeHandle(axis: .vertical)
          .frame(width: AppChromeStyle.resizeHandleWidth)

        CenterShellView(
          composerState: composerState,
          workspaceTabModel: workspaceTabModel,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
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
    .task {
      AppShellRouteContextProvider.currentActionContext = currentActionContext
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
  let workspaceTabModel: WorkspaceTabStripModel
  let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        WorkspaceTabStripView(
          model: workspaceTabModel,
          dispatchAction: dispatchWorkspaceTabAction
        )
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
