import IbudoCommands
import IbudoCore
import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerState = ComposerEmptyState.noTerminalTarget
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let workspaceTabLeadingInset: CGFloat
  private let showsWorkspaceTabStrip: Bool
  @State private var inspectorPresented = false
  @State private var composerPresented = false
  @State private var activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  private let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.currentActionContext = { ActionContextSnapshot() }
    self.currentBonsplitSurface = { nil }
    self.workspaceTabStripModel = { .placeholder }
    self.dispatchWorkspaceTabAction = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
    self.showsWorkspaceTabStrip = true
    self.commandPaletteController = commandPaletteController
  }

  init(
    currentActionContext: @escaping () -> ActionContextSnapshot,
    currentBonsplitSurface: @escaping () -> BonsplitWorkspaceTabSurface? = { nil },
    workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    workspaceTabLeadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth,
    showsWorkspaceTabStrip: Bool = true,
    commandPaletteController: CommandPaletteController? = nil
  ) {
    self.currentActionContext = currentActionContext
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceTabStripModel = workspaceTabStripModel
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.workspaceTabLeadingInset = workspaceTabLeadingInset
    self.showsWorkspaceTabStrip = showsWorkspaceTabStrip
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
      if showsWorkspaceTabStrip {
        WorkspaceTabStripView(
          model: workspaceTabStripModel(),
          dispatchAction: dispatchWorkspaceTabAction,
          leadingInset: workspaceTabLeadingInset
        )
      }

      CenterShellView(
        composerState: composerState,
        isComposerPresented: composerPresented,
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
  let isComposerPresented: Bool
  let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?

  var body: some View {
    ZStack(alignment: .bottom) {
      PaneCanvasView(
        surface: currentBonsplitSurface(),
        reservesComposerSpace: isComposerPresented
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if isComposerPresented {
        ComposerDrawerView(state: composerState)
          .frame(height: AppChromeStyle.composerHeight)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }
}

public struct AppShellViewMenuDescriptor: Equatable, Sendable {
  public struct Item: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let actionID: ActionID
    public let payload: [String: ActionPayload]

    public var request: ActionRequest {
      ActionRequest(id: actionID, payload: payload)
    }

    public init(
      id: String? = nil,
      title: String,
      actionID: ActionID,
      payload: [String: ActionPayload] = [:]
    ) {
      self.id = id ?? actionID.rawValue
      self.title = title
      self.actionID = actionID
      self.payload = payload
    }
  }

  public struct Section: Equatable, Sendable {
    public let title: String
    public let items: [Item]
  }

  public static let sections: [Section] = [
    Section(
      title: "Focus Pane",
      items: [
        Item(title: "Focus Left Split", actionID: "pane.focus_left"),
        Item(title: "Focus Right Split", actionID: "pane.focus_right"),
        Item(title: "Focus Up Split", actionID: "pane.focus_up"),
        Item(title: "Focus Down Split", actionID: "pane.focus_down"),
      ]),
    Section(
      title: "Move Pane",
      items: [
        Item(title: "Move to Left Split", actionID: "pane.move_left"),
        Item(title: "Move to Right Split", actionID: "pane.move_right"),
        Item(title: "Move to Up Split", actionID: "pane.move_up"),
        Item(title: "Move to Down Split", actionID: "pane.move_down"),
      ]),
    Section(
      title: "Split Pane",
      items: [
        Item(title: "Split Right", actionID: "pane.split_right"),
        Item(title: "Split Down", actionID: "pane.split_down"),
      ]),
    Section(
      title: "Maximize Pane",
      items: [
        Item(title: "Toggle Maximize", actionID: "pane.toggle_maximize")
      ]),
    Section(
      title: "Rename Pane",
      items: [
        Item(title: "Rename Pane...", actionID: "pane.rename"),
        Item(title: "Clear Pane Title", actionID: "pane.clear_title"),
      ]),
    Section(
      title: "Close Pane",
      items: [
        Item(title: "Close Pane", actionID: "pane.close")
      ]),
    Section(
      title: "Workspace Tab",
      items: numberedWorkspaceTabItems + [
        Item(
          id: "workspace_tab.goto.last",
          title: "Go to Last Tab",
          actionID: "workspace_tab.goto",
          payload: ["index": .number(0)]
        )
      ]),
  ]

  public static var paneOperations: [Item] {
    sections.flatMap(\.items)
  }

  private static let numberedWorkspaceTabItems = (1...9).map { index in
    Item(
      id: "workspace_tab.goto.\(index)",
      title: "Go to Tab \(index)",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(Double(index))]
    )
  }
}
