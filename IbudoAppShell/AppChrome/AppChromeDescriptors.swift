import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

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

  var closesWhenReselected: Bool {
    switch id {
    case .files, .git, .snippets, .ssh, .ports, .activity:
      true
    }
  }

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
      symbolName: "plusminus",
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
      symbolName: "ellipsis.curlybraces",
      contextStrategy: .appGlobal,
      unavailableTitle: "No snippets",
      unavailableDetail: "Create a snippet to paste or copy it from here.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
    RightSidebarModeDescriptor(
      id: .ports,
      label: "Ports",
      symbolName: "powerplug.portrait",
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
      contextStrategy: .appGlobal,
      unavailableTitle: "Activity diagnostics",
      unavailableDetail: "Read app-wide diagnostic state.",
      minimumWidth: 260,
      defaultWidth: 320,
      maximumWidth: 420
    ),
    RightSidebarModeDescriptor(
      id: .ssh,
      label: "SSH",
      symbolName: "lock.rectangle.stack",
      contextStrategy: .appGlobal,
      unavailableTitle: "SSH profiles unavailable",
      unavailableDetail: "Profile data could not be loaded.",
      minimumWidth: 240,
      defaultWidth: 300,
      maximumWidth: 380
    ),
  ]

  static let defaultMode = defaultModes[0]
}

extension Collection where Element == RightSidebarModeDescriptor {
  func statusBarActiveMode(
    sidebarPresentation: RightSidebarPresentationState
  ) -> RightSidebarModeDescriptor? {
    guard let activeModeID = sidebarPresentation.presentedMode
    else {
      return nil
    }

    return first { $0.id == activeModeID }
  }
}

struct AppShellComposerModel: Equatable {
  let workspaceTabID: WorkspaceTabID
  let draftBody: String
  let isVisible: Bool
  let drawerState: ComposerDrawerState
  let targetLabel: String
  let targetDetail: String
  let canCopy: Bool
  let canSend: Bool
  let inlineErrorText: String?
  let focusRequestNonce: Int
  let sourceCommentRows: [ComposerSourceCommentSummaryRow]

  init(projection: WorkspaceTabComposerProjection) {
    self.workspaceTabID = projection.workspaceTabID
    self.draftBody = projection.composerDraft.bodyText
    self.canCopy = projection.composerDraft.hasAuthorContent
    self.isVisible = projection.presentation.isVisible
    self.drawerState = projection.presentation.drawerState
    self.focusRequestNonce = projection.presentation.focusRequestNonce
    self.inlineErrorText = Self.inlineErrorText(for: projection.presentation.sendError)
    self.sourceCommentRows = projection.composerDraft.sourceComments.map {
      ComposerSourceCommentSummaryRow(
        id: $0.id,
        displayPath: [$0.location.remote?.sourceLabel, $0.displayPath].compactMap { $0 }.joined(separator: " · "),
        rangeLabel: projection.unavailableSourceCommentIDs.contains($0.id)
          ? "\($0.rangeLabel) · Source unavailable" : $0.rangeLabel,
        commentText: $0.commentText,
        canOpen: !projection.unavailableSourceCommentIDs.contains($0.id)
          && ($0.diffSide == nil || $0.diffProvenance?.changesContext != nil)
      )
    }

    switch projection.targetAvailability {
    case .available(let target):
      self.targetLabel = target.displayName
      self.targetDetail = "Ready"
      self.canSend = projection.composerDraft.hasAuthorContent
    case .unavailable(let reason):
      self.targetLabel = Self.unavailableTargetLabel(for: reason)
      self.targetDetail = Self.unavailableTargetDetail(for: reason)
      self.canSend = false
    }
  }

  var sourceCommentCount: Int {
    sourceCommentRows.count
  }

  var drawerHeight: CGFloat {
    switch drawerState {
    case .compact:
      AppChromeStyle.composerCompactHeight
    case .expanded:
      AppChromeStyle.composerExpandedHeight
    }
  }

  var toggleSizeActionID: ActionID {
    drawerState == .compact ? "composer.expand" : "composer.compact"
  }

  var toggleSizeSymbolName: String {
    drawerState == .compact
      ? "arrow.up.left.and.arrow.down.right"
      : "arrow.down.right.and.arrow.up.left"
  }

  private static func unavailableTargetLabel(
    for reason: ComposerTargetUnavailableReason
  ) -> String {
    switch reason {
    case .noWorkspaceTab:
      return "No workspace tab"
    case .noTerminalLikeTarget:
      return "No terminal target"
    case .staleTerminalLikeTarget:
      return "Target unavailable"
    }
  }

  private static func unavailableTargetDetail(
    for reason: ComposerTargetUnavailableReason
  ) -> String {
    switch reason {
    case .noWorkspaceTab:
      return "Select a workspace tab to enable send."
    case .noTerminalLikeTarget:
      return "Focus a terminal or SSH pane to enable send."
    case .staleTerminalLikeTarget:
      return "Focus an available terminal or SSH pane."
    }
  }

  private static func inlineErrorText(for error: ComposerSendErrorState?) -> String? {
    switch error {
    case nil:
      return nil
    case .targetUnavailable(let reason):
      return unavailableTargetDetail(for: reason)
    case .deliveryUnavailable:
      return "Paste target is not ready."
    case .deliveryFailed:
      return "Paste failed."
    }
  }
}

struct WorkspaceTabChromeDescriptor: Equatable {
  let hasBackground: Bool
  let hasBorder: Bool
  let hasActiveHairline: Bool

  static let newTabButtonHasBorder = false

  init(isSelected: Bool) {
    self.init(
      hasBackground: false,
      hasBorder: false,
      hasActiveHairline: isSelected
    )
  }

  init(hasBackground: Bool, hasBorder: Bool, hasActiveHairline: Bool = false) {
    self.hasBackground = hasBackground
    self.hasBorder = hasBorder
    self.hasActiveHairline = hasActiveHairline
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

  public func reorderTab(
    _ id: WorkspaceTabID,
    before destinationID: WorkspaceTabID?,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    var payload: [String: ActionPayload] = ["workspace_tab_id": .string(id.rawValue)]
    if let destinationID {
      payload["before_workspace_tab_id"] = .string(destinationID.rawValue)
    }
    return dispatch(ActionRequest(id: "workspace_tab.reorder", payload: payload))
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

public enum WorkspaceSwitcherControl: Equatable, Sendable {
  case select
  case rename
  case delete
}

public enum WorkspaceSwitcherMenuEntry: Equatable, Sendable {
  case workspace(WorkspaceID)
  case createWorkspace
}

public struct WorkspaceSwitcherPendingConfirmation: Equatable, Identifiable, Sendable {
  public let workspaceID: WorkspaceID
  public let prompt: ActionConfirmationPrompt

  public var id: String {
    "\(workspaceID.rawValue):\(prompt.id)"
  }

  public init(workspaceID: WorkspaceID, prompt: ActionConfirmationPrompt) {
    self.workspaceID = workspaceID
    self.prompt = prompt
  }
}

public struct WorkspaceSwitcherViewState: Equatable, Sendable {
  public var isPopoverPresented: Bool
  public var renamingWorkspaceID: WorkspaceID?
  public var confirmation: WorkspaceSwitcherPendingConfirmation?

  public init(
    isPopoverPresented: Bool = false,
    renamingWorkspaceID: WorkspaceID? = nil,
    confirmation: WorkspaceSwitcherPendingConfirmation? = nil
  ) {
    self.isPopoverPresented = isPopoverPresented
    self.renamingWorkspaceID = renamingWorkspaceID
    self.confirmation = confirmation
  }

  public mutating func beginRename(_ item: WorkspaceSwitcherItem) {
    renamingWorkspaceID = item.id
  }

  public mutating func cancelRename() {
    renamingWorkspaceID = nil
  }

  public mutating func finishCreate(_ result: ActionDispatchResult) {
    closePopoverAfterSuccess(result)
  }

  public mutating func finishSelect(_ result: ActionDispatchResult) {
    closePopoverAfterSuccess(result)
  }

  public mutating func finishRename(_ result: ActionDispatchResult?) {
    guard let result, result.isSucceeded else {
      return
    }
    renamingWorkspaceID = nil
    isPopoverPresented = false
  }

  public mutating func finishDelete(
    workspaceID: WorkspaceID,
    result: ActionDispatchResult
  ) {
    switch result {
    case .requiresConfirmation(let prompt):
      confirmation = WorkspaceSwitcherPendingConfirmation(
        workspaceID: workspaceID,
        prompt: prompt
      )
    case .succeeded:
      confirmation = nil
      isPopoverPresented = false
    case .failed, .unavailable:
      break
    }
  }

  private mutating func closePopoverAfterSuccess(_ result: ActionDispatchResult) {
    guard result.isSucceeded else {
      return
    }
    isPopoverPresented = false
  }
}

public struct WorkspaceSwitcherItem: Equatable, Identifiable, Sendable {
  public let id: WorkspaceID
  public let index: Int
  public let name: String
  public let isSelected: Bool
  public let isDefault: Bool

  public var availableControls: [WorkspaceSwitcherControl] {
    isDefault ? [.select] : [.select, .rename, .delete]
  }

  public init(
    id: WorkspaceID,
    index: Int,
    name: String,
    isSelected: Bool,
    isDefault: Bool
  ) {
    self.id = id
    self.index = index
    self.name = name
    self.isSelected = isSelected
    self.isDefault = isDefault
  }
}

public struct WorkspaceSwitcherModel: Equatable, Sendable {
  public let items: [WorkspaceSwitcherItem]
  public let selectedWorkspaceID: WorkspaceID

  public static let placeholder = WorkspaceSwitcherModel(
    items: [
      WorkspaceSwitcherItem(
        id: "base",
        index: 1,
        name: "base",
        isSelected: true,
        isDefault: true
      )
    ],
    selectedWorkspaceID: "base"
  )

  public var selectedItem: WorkspaceSwitcherItem? {
    items.first { $0.id == selectedWorkspaceID }
  }

  public var closedButtonTitle: String {
    guard let selectedItem else {
      return "Workspace"
    }
    return "\(selectedItem.index) \(selectedItem.name)"
  }

  public var menuEntries: [WorkspaceSwitcherMenuEntry] {
    items.map { .workspace($0.id) } + [.createWorkspace]
  }

  public init(items: [WorkspaceSwitcherItem], selectedWorkspaceID: WorkspaceID) {
    self.items = items
    self.selectedWorkspaceID = selectedWorkspaceID
  }

  public func createWorkspace(
    name: String? = nil,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(createWorkspaceRequest(name: name))
  }

  public func selectWorkspace(
    _ id: WorkspaceID,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(selectWorkspaceRequest(id))
  }

  public func renameWorkspace(
    _ id: WorkspaceID,
    name: String,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult? {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      return nil
    }
    return dispatch(renameWorkspaceRequest(id, name: trimmedName))
  }

  public func deleteWorkspace(
    _ id: WorkspaceID,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(deleteWorkspaceRequest(id))
  }

  public func deleteWorkspace(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation,
    dispatch: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(deleteWorkspaceRequest(id), confirmation)
  }

  public func createWorkspaceRequest(name: String? = nil) -> ActionRequest {
    let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmedName.isEmpty {
      return ActionRequest(id: "workspace.create")
    }
    return ActionRequest(id: "workspace.create", payload: ["name": .string(trimmedName)])
  }

  public func selectWorkspaceRequest(_ id: WorkspaceID) -> ActionRequest {
    ActionRequest(id: "workspace.select", payload: ["workspace_id": .string(id.rawValue)])
  }

  public func renameWorkspaceRequest(_ id: WorkspaceID, name: String) -> ActionRequest {
    ActionRequest(
      id: "workspace.rename",
      payload: ["workspace_id": .string(id.rawValue), "name": .string(name)]
    )
  }

  public func deleteWorkspaceRequest(_ id: WorkspaceID) -> ActionRequest {
    ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string(id.rawValue)])
  }
}

extension ActionDispatchResult {
  fileprivate var isSucceeded: Bool {
    if case .succeeded = self {
      return true
    }
    return false
  }
}
