import CoreGraphics
import IbudoCommands
import IbudoCore

enum ShellRegionID: String, CaseIterable, Equatable {
  case workspaceTabStrip
  case paneCanvas
  case rightSidebar
  case composerDrawer
  case statusBar
}

struct ShellRegionDescriptor: Equatable {
  let id: ShellRegionID
  let label: String

  static let defaultRegions: [ShellRegionDescriptor] = [
    ShellRegionDescriptor(id: .workspaceTabStrip, label: "Workspace Tabs"),
    ShellRegionDescriptor(id: .paneCanvas, label: "Pane Canvas"),
    ShellRegionDescriptor(id: .rightSidebar, label: "Right Sidebar"),
    ShellRegionDescriptor(id: .composerDrawer, label: "Composer"),
    ShellRegionDescriptor(id: .statusBar, label: "Status Bar"),
  ]
}

typealias RightSidebarModeID = PanelModeID

struct RightSidebarModeDescriptor: Equatable, Identifiable {
  let id: RightSidebarModeID
  let label: String
  let symbolName: String
  let contextStrategy: PanelContextStrategy
  let unavailableTitle: String
  let unavailableDetail: String
  let minimumWidth: CGFloat
  let defaultWidth: CGFloat
  let maximumWidth: CGFloat

  static let defaultModes: [RightSidebarModeDescriptor] = [
    RightSidebarModeDescriptor(
      id: .files,
      label: "Files",
      symbolName: "folder",
      contextStrategy: .terminalLike,
      unavailableTitle: "No terminal context",
      unavailableDetail: "Focus a terminal or SSH pane to browse files.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
    RightSidebarModeDescriptor(
      id: .git,
      label: "Git",
      symbolName: "point.3.connected.trianglepath.dotted",
      contextStrategy: .terminalLike,
      unavailableTitle: "No repo context",
      unavailableDetail: "Focus a terminal pane inside a Git repository.",
      minimumWidth: 260,
      defaultWidth: 320,
      maximumWidth: 420
    ),
    RightSidebarModeDescriptor(
      id: .snippets,
      label: "Snippets",
      symbolName: "text.quote",
      contextStrategy: .appGlobal,
      unavailableTitle: "Snippets storage pending",
      unavailableDetail: "Snippet data arrives after storage is implemented.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
    RightSidebarModeDescriptor(
      id: .ports,
      label: "Ports",
      symbolName: "network",
      contextStrategy: .localMachine,
      unavailableTitle: "Port detection pending",
      unavailableDetail: "Local port scanning is implemented in a later task.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
    RightSidebarModeDescriptor(
      id: .activity,
      label: "Activity",
      symbolName: "waveform.path.ecg",
      contextStrategy: .workspace,
      unavailableTitle: "Diagnostics store pending",
      unavailableDetail: "Activity events arrive after diagnostics storage exists.",
      minimumWidth: 260,
      defaultWidth: 320,
      maximumWidth: 420
    ),
    RightSidebarModeDescriptor(
      id: .ssh,
      label: "SSH",
      symbolName: "lock.rectangle.stack",
      contextStrategy: .appGlobal,
      unavailableTitle: "SSH profile loading pending",
      unavailableDetail: "SSH host discovery is implemented in a later task.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
  ]

  static let defaultMode = defaultModes[0]
}

struct ComposerEmptyState: Equatable {
  let targetLabel: String
  let detail: String
  let canSend: Bool

  static let noTerminalTarget = ComposerEmptyState(
    targetLabel: "No terminal target",
    detail: "Focus a terminal or SSH pane to enable send.",
    canSend: false
  )
}

struct WorkspaceTabChromeDescriptor: Equatable {
  let hasBackground: Bool
  let hasBorder: Bool

  static let newTabButtonHasBorder = false

  init(isSelected: Bool) {
    self.init(hasBackground: isSelected, hasBorder: isSelected)
  }

  init(hasBackground: Bool, hasBorder: Bool) {
    self.hasBackground = hasBackground
    self.hasBorder = hasBorder
  }
}

struct WorkspaceTabCloseChromeDescriptor: Equatable {
  let reservesSlot: Bool
  let showsSymbol: Bool

  init(isHovered: Bool, isOnlyTab: Bool) {
    self.init(
      reservesSlot: !isOnlyTab,
      showsSymbol: isHovered && !isOnlyTab
    )
  }

  init(reservesSlot: Bool, showsSymbol: Bool) {
    self.reservesSlot = reservesSlot
    self.showsSymbol = showsSymbol
  }
}

public struct WorkspaceTabStripItem: Equatable, Identifiable, Sendable {
  public let id: WorkspaceTabID
  public let index: Int
  public let title: String
  public let isSelected: Bool

  public init(id: WorkspaceTabID, index: Int, title: String, isSelected: Bool) {
    self.id = id
    self.index = index
    self.title = title
    self.isSelected = isSelected
  }
}

public struct WorkspaceTabStripModel: Equatable, Sendable {
  public let tabs: [WorkspaceTabStripItem]
  public let selectedTabID: WorkspaceTabID

  public var selectedTabTitle: String {
    tabs.first(where: { $0.id == selectedTabID })?.title ?? "Tab"
  }

  public init(tabs: [WorkspaceTabStripItem], selectedTabID: WorkspaceTabID) {
    self.tabs = tabs
    self.selectedTabID = selectedTabID
  }

  public static let placeholder = WorkspaceTabStripModel(
    tabs: [
      WorkspaceTabStripItem(
        id: WorkspaceTabID("workspace-tab-0"),
        index: 1,
        title: "Tab 1",
        isSelected: true
      )
    ],
    selectedTabID: WorkspaceTabID("workspace-tab-0")
  )

  public func createTab(dispatch: (ActionRequest) -> ActionDispatchResult) -> ActionDispatchResult {
    dispatch(ActionRequest(id: "workspace_tab.create"))
  }

  public func closeTab(
    _ id: WorkspaceTabID,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string(id.rawValue)]
      )
    )
  }

  public func selectTab(
    _ id: WorkspaceTabID,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string(id.rawValue)]
      )
    )
  }
}
