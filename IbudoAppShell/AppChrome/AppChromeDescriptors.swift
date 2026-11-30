import CoreGraphics
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

typealias RightSidebarModeID = PanelModeID

struct RightSidebarModeDescriptor: Equatable, Identifiable {
  let id: RightSidebarModeID
  let label: String
  let symbolName: String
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
      if projection.presentation.sendPending {
        self.targetDetail = "Sending…"
        self.canSend = false
      } else {
        self.targetDetail = projection.commentsReady ? "Ready" : "Loading comments…"
        self.canSend = projection.commentsReady && projection.composerDraft.hasAuthorContent
      }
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
    case .deliveryUnavailable(.commentRemovalPending):
      return "Composer comment removal is still in progress."
    case .deliveryUnavailable:
      return "Paste target is not ready."
    case .deliveryFailed(.terminalPasteOutcomeUnknown):
      return ComposerSendDiagnosticCode.pasteOutcomeUnknownMessage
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

  public static func renameTabRequest(_ id: WorkspaceTabID, title: String) -> ActionRequest {
    ActionRequest(
      id: "workspace_tab.rename",
      payload: ["workspace_tab_id": .string(id.rawValue), "title": .string(title)]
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

public enum WorkspaceSwitcherAction: Equatable, Sendable {
  case select(ServerResourceReference)
  case rename(ServerResourceReference, name: String, graphID: UUID? = nil)
  case delete(ServerResourceReference, graphID: UUID? = nil)
  case create(serverID: String)
  case retry(serverID: String)
  case addServer
}

public enum WorkspaceSwitcherMenuEntry: Equatable, Sendable {
  case workspace(ServerResourceReference)
  case sectionAction(WorkspaceSwitcherAction)
  case footerAction(WorkspaceSwitcherAction)

  var action: WorkspaceSwitcherAction {
    switch self {
    case .workspace(let workspace): .select(workspace)
    case .sectionAction(let action), .footerAction(let action): action
    }
  }
}

public struct WorkspaceSwitcherPendingConfirmation: Equatable, Identifiable, Sendable {
  public let workspace: ServerResourceReference
  public let prompt: ActionConfirmationPrompt
  public let graphID: UUID?

  public var id: ID { ID(workspace: workspace, promptID: prompt.id, graphID: graphID) }

  public struct ID: Hashable, Sendable {
    let workspace: ServerResourceReference
    let promptID: String
    let graphID: UUID?
  }
}

public struct WorkspaceSwitcherViewState: Equatable, Sendable {
  public var isPopoverPresented: Bool
  public var renamingWorkspaceID: ServerResourceReference?
  public var confirmation: WorkspaceSwitcherPendingConfirmation?

  public init(
    isPopoverPresented: Bool = false,
    renamingWorkspaceID: ServerResourceReference? = nil,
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
    workspace: ServerResourceReference,
    graphID: UUID? = nil,
    result: ActionDispatchResult
  ) {
    switch result {
    case .requiresConfirmation(let prompt):
      confirmation = WorkspaceSwitcherPendingConfirmation(
        workspace: workspace,
        prompt: prompt,
        graphID: graphID
      )
    case .succeeded:
      confirmation = nil
      isPopoverPresented = false
    case .unavailable(let refusal) where refusal.diagnosticCode == "remote_workspace_offline":
      confirmation = nil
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
  public let id: ServerResourceReference
  public let index: Int
  public let name: String
  public let isSelected: Bool
  public let isDefault: Bool
  public let graphID: UUID?

  public var availableControls: [WorkspaceSwitcherControl] {
    isDefault ? [.select] : [.select, .rename, .delete]
  }

  public init(
    id: ServerResourceReference,
    index: Int,
    name: String,
    isSelected: Bool,
    isDefault: Bool,
    graphID: UUID? = nil
  ) {
    self.id = id
    self.index = index
    self.name = name
    self.isSelected = isSelected
    self.isDefault = isDefault
    self.graphID = graphID
  }
}

public struct WorkspaceSwitcherSection: Equatable, Identifiable, Sendable {
  public enum Status: Equatable, Sendable {
    case connected
    case offline
    case off
    case connecting
    case loading
    case unavailable(reason: String)

    var label: String {
      switch self {
      case .connected: "Connected"
      case .offline: "Offline"
      case .off: "Off"
      case .connecting: "Connecting…"
      case .loading: "Loading…"
      case .unavailable(let reason): reason
      }
    }
  }

  public struct Workspace: Equatable, Sendable {
    public let id: WorkspaceID
    public let name: String
    public let isDefault: Bool

    public init(id: WorkspaceID, name: String, isDefault: Bool) {
      self.id = id
      self.name = name
      self.isDefault = isDefault
    }
  }

  public let id: String
  public let name: String
  public let status: Status
  public let workspaces: [Workspace]
  public let deviceKind: ServerDeviceKind
  public let color: RemoteServerColor?
  public let graphID: UUID?

  public init(
    id: String, name: String, status: Status, workspaces: [Workspace] = [], graphID: UUID? = nil,
    deviceKind: ServerDeviceKind = .server, color: RemoteServerColor? = nil
  ) {
    self.id = id
    self.name = name
    self.status = status
    self.workspaces = workspaces
    self.deviceKind = deviceKind
    self.color = color
    self.graphID = graphID
  }

  public func rows(selected: ServerResourceReference?) -> [WorkspaceSwitcherItem] {
    guard status == .connected else { return [] }
    return workspaces.enumerated().map { offset, workspace in
      let reference = ServerResourceReference(serverID: id, resourceID: workspace.id.rawValue)
      return WorkspaceSwitcherItem(
        id: reference, index: offset + 1, name: workspace.name,
        isSelected: reference == selected, isDefault: workspace.isDefault, graphID: graphID
      )
    }
  }

  var headerAction: WorkspaceSwitcherMenuEntry? {
    switch status {
    case .connected: .sectionAction(.create(serverID: id))
    case .offline, .unavailable: .sectionAction(.retry(serverID: id))
    case .connecting, .loading, .off: nil
    }
  }

  var accessibilityTitle: String { "\(name), \(status.label)" }
}

public struct WorkspaceSwitcherModel: Equatable, Sendable {
  public let local: WorkspaceSwitcherSection
  public let remotes: [WorkspaceSwitcherSection]
  public let selectedItem: WorkspaceSwitcherItem?
  private let selectedServerID: String?

  public static let placeholder = WorkspaceSwitcherModel(
    localWorkspaces: [.init(id: "base", name: "base", isDefault: true)],
    selectedWorkspaceID: "base"
  )

  public var sections: [WorkspaceSwitcherSection] { [local] + remotes }
  public var showsSectionHeaders: Bool { !remotes.isEmpty }
  public var items: [WorkspaceSwitcherItem] { sections.flatMap { rows(in: $0) } }

  public var selectedWorkspaceID: WorkspaceID {
    WorkspaceID(selectedItem?.id.resourceID ?? "base")
  }

  public var selectedSection: WorkspaceSwitcherSection {
    sections.first { $0.id == selectedServerID } ?? local
  }

  var footerCreate: WorkspaceSwitcherMenuEntry {
    .footerAction(.create(serverID: selectedServerID ?? local.id))
  }

  var canCreateOnSelectedServer: Bool { canPerform(footerCreate.action) }

  public var closedButtonTitle: String {
    guard let selectedItem else { return "Workspace" }
    return "\(selectedItem.index) \(selectedItem.name)"
  }

  var closedButtonAccessibilityTitle: String {
    let server = selectedSection.id == local.id ? local.name : selectedSection.accessibilityTitle
    return "\(closedButtonTitle), \(server)"
  }

  public var menuEntries: [WorkspaceSwitcherMenuEntry] {
    var entries = sections.flatMap { section in
      let header = showsSectionHeaders ? section.headerAction.map { [$0] } ?? [] : []
      return header + rows(in: section).map { .workspace($0.id) }
    }
    if canCreateOnSelectedServer { entries.append(footerCreate) }
    entries.append(.footerAction(.addServer))
    return entries
  }

  public init(
    local: WorkspaceSwitcherSection,
    remotes: [WorkspaceSwitcherSection],
    selectedItem: WorkspaceSwitcherItem?,
    selectedServerID: String? = nil
  ) {
    self.local = local
    self.remotes = remotes
    self.selectedItem = selectedItem
    self.selectedServerID = selectedServerID ?? selectedItem?.id.serverID
  }

  public init(
    localWorkspaces: [WorkspaceSwitcherSection.Workspace], selectedWorkspaceID: WorkspaceID
  ) {
    let local = WorkspaceSwitcherSection(
      id: "local", name: "This Mac", status: .connected, workspaces: localWorkspaces
    )
    let selected = ServerResourceReference(
      serverID: local.id, resourceID: selectedWorkspaceID.rawValue)
    self.init(
      local: local, remotes: [],
      selectedItem: local.rows(selected: selected).first(where: \.isSelected))
  }

  public func rows(in section: WorkspaceSwitcherSection) -> [WorkspaceSwitcherItem] {
    section.rows(selected: selectedItem?.id)
  }

  public func perform(
    _ action: WorkspaceSwitcherAction,
    confirmation: ActionDispatchConfirmation = .none,
    dispatchRemote: (
      (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult
    )? = nil,
    dispatchLocal: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    let unavailable = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "Workspace switcher action is unavailable.",
        diagnosticCode: "workspace_switcher_action_unavailable"
      )
    )
    guard canPerform(action) else {
      // An offline server has no rows. Let the runtime reject the pending confirmation.
      if case .delete(let workspace, _) = action, case .confirmed = confirmation,
        workspace.serverID != local.id,
        !remotes.contains(where: { $0.id == workspace.serverID && $0.status == .connected })
      {
        return dispatchRemote?(action, confirmation) ?? unavailable
      }
      return unavailable
    }
    if let request = localRequest(for: action) {
      return dispatchLocal(request, confirmation)
    }
    return dispatchRemote?(action, confirmation) ?? unavailable
  }

  private func canPerform(_ action: WorkspaceSwitcherAction) -> Bool {
    switch action {
    case .select(let workspace):
      items.contains { $0.id == workspace }
    case .rename(let workspace, let name, _):
      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && items.contains { $0.id == workspace && !$0.isDefault }
    case .delete(let workspace, _):
      items.contains { $0.id == workspace && !$0.isDefault }
    case .create(let serverID):
      sections.contains { $0.id == serverID && $0.status == .connected }
    case .retry(let serverID):
      remotes.contains { $0.id == serverID && $0.headerAction == .sectionAction(action) }
    case .addServer:
      true
    }
  }

  private func localRequest(for action: WorkspaceSwitcherAction) -> ActionRequest? {
    switch action {
    case .addServer:
      ActionRequest(id: "servers.add")
    case .create(let serverID) where serverID == local.id:
      ActionRequest(id: "workspace.create")
    case .select(let workspace) where workspace.serverID == local.id:
      ActionRequest(
        id: "workspace.select", payload: ["workspace_id": .string(workspace.resourceID)])
    case .rename(let workspace, let name, _) where workspace.serverID == local.id:
      ActionRequest(
        id: "workspace.rename",
        payload: [
          "workspace_id": .string(workspace.resourceID),
          "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
      )
    case .delete(let workspace, _) where workspace.serverID == local.id:
      ActionRequest(
        id: "workspace.delete", payload: ["workspace_id": .string(workspace.resourceID)])
    default:
      nil
    }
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
