import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

public struct MainWindowView: View {
  private let commandPaletteController: CommandPaletteController?
  private let currentActionContext: () -> ActionContextSnapshot
  private let onWindowResolved: (NSWindow) -> Void

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.currentActionContext = currentActionContext
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground()
        .ignoresSafeArea()

      AppShellView(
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
