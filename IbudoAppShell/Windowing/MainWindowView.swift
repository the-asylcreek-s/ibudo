import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

private final class MainWindowReference {
  weak var window: NSWindow?

  init(_ window: NSWindow) {
    self.window = window
  }
}

public struct MainWindowView: View {
  private let commandPaletteController: CommandPaletteController?
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: (NSWindow?) -> BonsplitWorkspaceTabSurface?
  private let onWindowResolved: (NSWindow) -> Void
  @State private var resolvedWindow: MainWindowReference?

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    currentBonsplitSurface: @escaping (NSWindow?) -> BonsplitWorkspaceTabSurface? = { _ in nil },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.currentActionContext = currentActionContext
    self.currentBonsplitSurface = currentBonsplitSurface
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground()
        .ignoresSafeArea()

      AppShellView(
        currentActionContext: currentActionContext,
        currentBonsplitSurface: { currentBonsplitSurface(resolvedWindow?.window) },
        commandPaletteController: commandPaletteController
      )
    }
    .frame(minWidth: AppChromeStyle.windowMinWidth, minHeight: AppChromeStyle.windowMinHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .containerBackground(.clear, for: .window)
    .background(
      WindowAccessor { window in
        resolvedWindow = MainWindowReference(window)
        onWindowResolved(window)
      }
    )
  }
}
