import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

public struct MainWindowView: View {
  private let commandPaletteController: CommandPaletteController?
  private let workspaceTabModel: WorkspaceTabStripModel
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let currentActionContext: () -> ActionContextSnapshot
  private let onWindowResolved: (NSWindow) -> Void

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    workspaceTabModel: WorkspaceTabStripModel = .placeholder,
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab actions are unavailable before runtime is ready.",
          diagnosticCode: "workspace_tab_dispatch_unavailable"
        ))
    },
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.workspaceTabModel = workspaceTabModel
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.currentActionContext = currentActionContext
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    ZStack {
      WindowMaterialBackground()
        .ignoresSafeArea()

      IbudoTheme.background
        .opacity(IbudoTheme.backgroundOpacity)
        .ignoresSafeArea()

      AppShellView(
        workspaceTabModel: workspaceTabModel,
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        currentActionContext: currentActionContext,
        commandPaletteController: commandPaletteController
      )
    }
    .frame(minWidth: AppChromeStyle.windowMinWidth, minHeight: AppChromeStyle.windowMinHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .containerBackground(.clear, for: .window)
    .background(WindowAccessor(onResolve: onWindowResolved))
  }
}

struct WindowMaterialBackground: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .hudWindow
    view.blendingMode = .behindWindow
    view.state = .active
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
    nsView.material = .hudWindow
    nsView.blendingMode = .behindWindow
    nsView.state = .active
  }
}
