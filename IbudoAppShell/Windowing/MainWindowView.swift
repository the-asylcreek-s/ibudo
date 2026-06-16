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
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let onWindowResolved: (NSWindow) -> Void
  @State private var resolvedWindow: MainWindowReference?
  @State private var workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    currentBonsplitSurface: @escaping (NSWindow?) -> BonsplitWorkspaceTabSurface? = { _ in nil },
    workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.currentActionContext = currentActionContext
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceTabStripModel = workspaceTabStripModel
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground()
        .ignoresSafeArea()

      AppShellView(
        currentActionContext: currentActionContext,
        currentBonsplitSurface: { currentBonsplitSurface(resolvedWindow?.window) },
        workspaceTabStripModel: workspaceTabStripModel,
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        workspaceTabLeadingInset: workspaceTabLeadingInset,
        showsWorkspaceTabStrip: false,
        commandPaletteController: commandPaletteController
      )
    }
    .frame(minWidth: AppChromeStyle.windowMinWidth, minHeight: AppChromeStyle.windowMinHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .containerBackground(.clear, for: .window)
    .background(
      WindowAccessor { window in
        resolvedWindow = MainWindowReference(window)
        workspaceTabLeadingInset = AppChromeStyle.workspaceTabLeadingInset(for: window)
        onWindowResolved(window)
      }
    )
  }
}
