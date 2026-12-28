import Foundation
import IbudoCore

public struct ActionContextSnapshot: Equatable, Sendable {
  public var focusedWindowID: String?
  public var modalState: String?
  public var configState: String?
  public var keymapState: String?
  public var workspace: WorkspaceActionContext?
  public var workspaceTab: WorkspaceTabContext?
  public var keyboardOwnerPane: PaneActionContext?
  public var selectedPane: PaneActionContext?
  public var deliveryTargetPane: PaneActionContext?
  public var lastTerminalLikePane: TerminalLikeActionContext?
  public var activePanelMode: PanelModeID?
  public var selectedPanelItemID: String?
  public var repo: RepoActionContext?
  public var composerFocused: Bool
  /// The keyboard is inside the side panel, not only the panel showing.
  public var panelHasKeyboard: Bool

  public init(
    focusedWindowID: String? = nil,
    modalState: String? = nil,
    configState: String? = nil,
    keymapState: String? = nil,
    workspace: WorkspaceActionContext? = nil,
    workspaceTab: WorkspaceTabContext? = nil,
    keyboardOwnerPane: PaneActionContext? = nil,
    selectedPane: PaneActionContext? = nil,
    deliveryTargetPane: PaneActionContext? = nil,
    lastTerminalLikePane: TerminalLikeActionContext? = nil,
    activePanelMode: PanelModeID? = nil,
    selectedPanelItemID: String? = nil,
    repo: RepoActionContext? = nil,
    composerFocused: Bool = false,
    panelHasKeyboard: Bool = false
  ) {
    self.focusedWindowID = focusedWindowID
    self.modalState = modalState
    self.configState = configState
    self.keymapState = keymapState
    self.workspace = workspace
    self.workspaceTab = workspaceTab
    self.keyboardOwnerPane = keyboardOwnerPane
    self.selectedPane = selectedPane
    self.deliveryTargetPane = deliveryTargetPane
    self.lastTerminalLikePane = lastTerminalLikePane
    self.activePanelMode = activePanelMode
    self.selectedPanelItemID = selectedPanelItemID
    self.repo = repo
    self.composerFocused = composerFocused
    self.panelHasKeyboard = panelHasKeyboard
  }

  public var selectedOrCurrentPane: PaneActionContext? {
    selectedPane
  }

  public var commandDeliveryTargetPane: PaneActionContext? {
    deliveryTargetPane
  }
}

public struct WorkspaceActionContext: Equatable, Sendable {
  public let id: WorkspaceID
  public let index: Int
  public let name: String

  public init(id: WorkspaceID, index: Int, name: String) {
    self.id = id
    self.index = index
    self.name = name
  }
}

public struct WorkspaceTabContext: Equatable, Sendable {
  public let id: WorkspaceTabID
  public let index: Int
  public let title: String

  public init(id: WorkspaceTabID, index: Int, title: String) {
    self.id = id
    self.index = index
    self.title = title
  }
}

public struct PaneActionContext: Equatable, Sendable {
  public let id: PaneContentID
  public let index: Int
  public let kind: PaneKind
  public let title: String
  public let localCWD: String?
  public let remoteCWD: String?
  public let resolvedTerminalContext: ResolvedTerminalContextSnapshot?

  public init(
    id: PaneContentID,
    index: Int,
    kind: PaneKind,
    title: String,
    localCWD: String? = nil,
    remoteCWD: String? = nil,
    resolvedTerminalContext: ResolvedTerminalContextSnapshot? = nil
  ) {
    self.id = id
    self.index = index
    self.kind = kind
    self.title = title
    self.localCWD = localCWD
    self.remoteCWD = remoteCWD
    self.resolvedTerminalContext = resolvedTerminalContext
  }

  public static func == (lhs: PaneActionContext, rhs: PaneActionContext) -> Bool {
    lhs.id == rhs.id
      && lhs.index == rhs.index
      && lhs.kind == rhs.kind
      && lhs.title == rhs.title
      && lhs.localCWD == rhs.localCWD
      && lhs.remoteCWD == rhs.remoteCWD
      && lhs.resolvedTerminalContext?.contextTarget == rhs.resolvedTerminalContext?.contextTarget
  }
}

public struct TerminalLikeActionContext: Equatable, Sendable {
  public let id: PaneContentID
  public let sourcePaneTitle: String?
  public let sourcePaneIndex: Int?
  public let localCWD: String?
  public let remoteCWD: String?
  public let resolvedTerminalContext: ResolvedTerminalContextSnapshot?

  public init(
    id: PaneContentID,
    sourcePaneTitle: String? = nil,
    sourcePaneIndex: Int? = nil,
    localCWD: String? = nil,
    remoteCWD: String? = nil,
    resolvedTerminalContext: ResolvedTerminalContextSnapshot? = nil
  ) {
    self.id = id
    self.sourcePaneTitle = sourcePaneTitle
    self.sourcePaneIndex = sourcePaneIndex
    self.localCWD = localCWD
    self.remoteCWD = remoteCWD
    self.resolvedTerminalContext = resolvedTerminalContext
  }

  public static func == (lhs: TerminalLikeActionContext, rhs: TerminalLikeActionContext) -> Bool {
    lhs.id == rhs.id
      && lhs.sourcePaneTitle == rhs.sourcePaneTitle
      && lhs.sourcePaneIndex == rhs.sourcePaneIndex
      && lhs.localCWD == rhs.localCWD
      && lhs.remoteCWD == rhs.remoteCWD
      && lhs.resolvedTerminalContext?.contextTarget == rhs.resolvedTerminalContext?.contextTarget
  }
}

public struct RepoActionContext: Equatable, Sendable {
  public let repositoryID: GitRepositoryID
  public let root: String
  public let branch: String?
  public let contextGeneration: Int?
  public let hasStagedChanges: Bool
  public let hasUnstagedChanges: Bool
  public let selectedTarget: String?
  /// The pane that supplies the repository: the focused pane, or the SSH pane behind a remote
  /// preview or diff.
  public let sourcePaneContentID: PaneContentID?

  public init(
    root: String,
    repositoryID: GitRepositoryID? = nil,
    branch: String? = nil,
    contextGeneration: Int? = nil,
    hasStagedChanges: Bool = false,
    hasUnstagedChanges: Bool = false,
    selectedTarget: String? = nil,
    sourcePaneContentID: PaneContentID? = nil
  ) {
    self.sourcePaneContentID = sourcePaneContentID
    self.repositoryID = repositoryID ?? GitRepositoryID(root: root)
    self.root = repositoryID?.root ?? root
    self.branch = branch
    self.contextGeneration = contextGeneration
    self.hasStagedChanges = hasStagedChanges
    self.hasUnstagedChanges = hasUnstagedChanges
    self.selectedTarget = selectedTarget
  }
}
