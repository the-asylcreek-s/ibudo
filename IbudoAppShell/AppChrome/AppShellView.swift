import IbudoCommands
import IbudoCore
import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerState = ComposerEmptyState.noTerminalTarget
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
  @State private var inspectorPresented = true
  @State private var activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  private let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.currentActionContext = { ActionContextSnapshot() }
    self.currentBonsplitSurface = { nil }
    self.commandPaletteController = commandPaletteController
  }

  init(
    currentActionContext: @escaping () -> ActionContextSnapshot,
    currentBonsplitSurface: @escaping () -> BonsplitWorkspaceTabSurface? = { nil },
    commandPaletteController: CommandPaletteController? = nil
  ) {
    self.currentActionContext = currentActionContext
    self.currentBonsplitSurface = currentBonsplitSurface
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
      CenterShellView(
        composerState: composerState,
        currentBonsplitSurface: currentBonsplitSurface
      )

      StatusBarView(modes: sidebarModes, activeMode: activeSidebarMode)
        .frame(height: AppChromeStyle.statusBarHeight)
    }
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
  let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?

  var body: some View {
    ZStack(alignment: .bottom) {
      PaneCanvasView(surface: currentBonsplitSurface())
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      ComposerDrawerView(state: composerState)
        .frame(height: AppChromeStyle.composerHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
