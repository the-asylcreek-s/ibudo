import Foundation
import IbudoCore

public struct WorkspaceTabRecord: Equatable, Sendable, Identifiable {
  public var id: WorkspaceTabID
  public var displayIndex: Int
  public var userTitleOverride: String?
  public var fallbackTitle: String
  public var layoutState: WorkspaceTabLayoutState
  public var paneContents: [PaneContentRecord]
  public var composerState: ComposerTabState
  public var sidebarState: RightSidebarTabState
  public var focusState: WorkspaceTabFocusState
  public var maximizedPaneContentID: PaneContentID?
  public var createdAt: Date
  public var updatedAt: Date

  public var effectiveTitle: String {
    userTitleOverride ?? fallbackTitle
  }

  /// The window's name: the user's rename, else whatever its focused pane shows.
  public var actionContextTitle: String {
    userTitleOverride
      ?? paneContents.first { $0.id == focusState.selectedPaneContentID }?.effectiveTitle
      ?? fallbackTitle
  }

  public func isPaneVisible(_ paneID: PaneContentID) -> Bool {
    if let maximizedPaneContentID { return maximizedPaneContentID == paneID }
    return layoutState.slotRecords.contains { slot in
      (slot.selectedContentID ?? slot.contentIDs.first) == paneID
    }
  }

  /// Maximize follows focus inside its slot and ends when focus leaves the slot, so the keyboard
  /// never goes to a pane that is not on screen.
  mutating func syncMaximizedPaneToFocus() {
    guard let maximizedPaneContentID, let focusedPaneID = focusState.selectedPaneContentID else {
      return
    }
    self.maximizedPaneContentID =
      layoutState.sharesSlot(maximizedPaneContentID, focusedPaneID) ? focusedPaneID : nil
  }

  public init(
    id: WorkspaceTabID,
    displayIndex: Int,
    userTitleOverride: String? = nil,
    fallbackTitle: String,
    layoutState: WorkspaceTabLayoutState,
    paneContents: [PaneContentRecord],
    composerState: ComposerTabState = ComposerTabState(),
    sidebarState: RightSidebarTabState = RightSidebarTabState(),
    focusState: WorkspaceTabFocusState,
    maximizedPaneContentID: PaneContentID? = nil,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.displayIndex = displayIndex
    self.userTitleOverride = userTitleOverride
    self.fallbackTitle = fallbackTitle
    self.layoutState = layoutState
    self.paneContents = paneContents
    self.composerState = composerState
    self.sidebarState = sidebarState
    self.focusState = focusState
    self.maximizedPaneContentID = maximizedPaneContentID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public struct PaneContentRecord: Equatable, Sendable, Identifiable {
  public var terminalTitleSource: TerminalTitleSource {
    if titleOverride != nil {
      return .userOverride
    }
    if terminalContext?.titleMetadata.programTitle != nil
      || sshTerminalContext?.titleMetadata.programTitle != nil
    {
      return .program
    }
    return .fallback
  }

  public var id: PaneContentID
  public var displayIndex: Int
  public var kind: PaneKind
  public var terminalContext: TerminalPaneContext?
  public var sshTerminalContext: SSHTerminalPaneContext?
  public var filePreviewContext: FilePreviewPaneContext?
  public var browserContext: BrowserPaneContext?
  public var diffContext: DiffPaneContext?
  public var titleOverride: String?
  public var fallbackTitle: String
  /// Home on the Mac that runs the pane, which is the owner's in a forwarded workspace.
  public var homeDirectory = NSHomeDirectory()

  public var effectiveTitle: String {
    if kind == .browser, let browserContext {
      return BrowserPaneTitleResolver.title(
        userTitleOverride: titleOverride,
        context: browserContext,
        fallbackPaneTitle: fallbackTitle
      )
    }

    return titleOverride
      ?? (terminalContext?.titleMetadata.programTitle).map(ShellTitleFormatter.displayTitle)
      ?? (sshTerminalContext?.titleMetadata.programTitle).map(ShellTitleFormatter.displayTitle)
      ?? filePreviewDefaultTitle
      ?? diffDefaultTitle
      ?? untitledTerminalFolder
      ?? (kind.isTerminalLike ? ShellTitleFormatter.displayTitle(fallbackTitle) : fallbackTitle)
  }

  /// Names a terminal whose shell sends no title. A restored program title in `fallbackTitle` wins;
  /// only the numbered default, which starts at 1 in every tab, gives way to the folder.
  private var untitledTerminalFolder: String? {
    let numberedDefault = "Terminal "
    guard kind == .terminal, fallbackTitle.hasPrefix(numberedDefault),
      Int(fallbackTitle.dropFirst(numberedDefault.count)) != nil,
      let folder = terminalContext?.effectiveCWD, folder.hasPrefix("/")
    else { return nil }
    return folder == homeDirectory ? "~" : (folder as NSString).lastPathComponent
  }

  private var filePreviewDefaultTitle: String? {
    guard kind == .filePreview, let path = filePreviewContext?.location.path else {
      return nil
    }

    let basename = (path as NSString).lastPathComponent
    return basename.isEmpty ? nil : basename
  }

  private var diffDefaultTitle: String? {
    guard kind == .diff, let diffContext else {
      return nil
    }

    let basename = (diffContext.repoRoot as NSString).lastPathComponent
    let folder = basename.isEmpty ? "Diff" : basename
    if case .commit(let objectID) = diffContext.capturedSource {
      return "\(objectID.rawValue.prefix(7)) · \(folder)"
    }
    return folder
  }

  public init(
    id: PaneContentID,
    displayIndex: Int,
    kind: PaneKind,
    terminalContext: TerminalPaneContext? = nil,
    sshTerminalContext: SSHTerminalPaneContext? = nil,
    filePreviewContext: FilePreviewPaneContext? = nil,
    browserContext: BrowserPaneContext? = nil,
    diffContext: DiffPaneContext? = nil,
    titleOverride: String? = nil,
    fallbackTitle: String
  ) {
    self.id = id
    self.displayIndex = displayIndex
    self.kind = kind
    self.terminalContext = terminalContext
    self.sshTerminalContext = sshTerminalContext
    self.filePreviewContext = filePreviewContext
    self.browserContext = browserContext
    self.diffContext = diffContext
    self.titleOverride = titleOverride
    self.fallbackTitle = fallbackTitle
  }
}

public enum WorkspaceTabLocalFilePreviewCreateResult: Equatable, Sendable {
  case created(PaneContentID)
  case focusedExisting(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case invalidContext
  case layoutRejected(String)
}

public enum WorkspaceTabLocalTerminalCreateResult: Equatable, Sendable {
  case created(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case layoutRejected(String)
}

public enum WorkspaceTabSSHTerminalCreateResult: Equatable, Sendable {
  case created(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case layoutRejected(String)
}

public enum WorkspaceTabBrowserCreateResult: Equatable, Sendable {
  case created(PaneContentID)
  case focusedExisting(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case invalidContext
  case layoutRejected(String)
}

public enum WorkspaceTabDiffPaneCreateResult: Equatable, Sendable {
  case created(PaneContentID)
  case focusedExisting(PaneContentID)
  case tabNotFound(WorkspaceTabID)
  case invalidContext
  case layoutRejected(String)
}

public struct ComposerTabState: Equatable, Sendable {
  public var composerDraft: ComposerDraft
  public var presentation: ComposerPresentationState

  public init(
    composerDraft: ComposerDraft = ComposerDraft(),
    presentation: ComposerPresentationState = ComposerPresentationState()
  ) {
    self.composerDraft = composerDraft
    self.presentation = presentation
  }

  public init(draft: String, isExpanded: Bool) {
    self.composerDraft = ComposerDraft(bodyText: draft)
    self.presentation = ComposerPresentationState(
      isVisible: false,
      drawerState: isExpanded ? .expanded : .compact
    )
  }

  public var draft: String {
    get {
      composerDraft.bodyText
    }
    set {
      composerDraft.bodyText = newValue
    }
  }

  public var isExpanded: Bool {
    get {
      presentation.drawerState == .expanded
    }
    set {
      presentation.drawerState = newValue ? .expanded : .compact
    }
  }
}

public struct WorkspaceTabComposerProjection: Equatable, Sendable {
  public var commentsReady = true
  /// The last attempt to load the comments failed; another follows.
  public var commentsFailed = false
  public var serverOffline = false
  public let workspaceTabID: WorkspaceTabID
  public let composerDraft: ComposerDraft
  public let presentation: ComposerPresentationState
  public let unavailableSourceCommentIDs: Set<ComposerSourceCommentID>
  public let targetAvailability: ComposerTargetAvailability

  public init(
    workspaceTabID: WorkspaceTabID,
    composerDraft: ComposerDraft,
    presentation: ComposerPresentationState,
    targetAvailability: ComposerTargetAvailability,
    unavailableSourceCommentIDs: Set<ComposerSourceCommentID> = []
  ) {
    self.workspaceTabID = workspaceTabID
    self.composerDraft = composerDraft
    self.presentation = presentation
    self.targetAvailability = targetAvailability
    self.unavailableSourceCommentIDs = unavailableSourceCommentIDs
  }
}

public enum WorkspaceTabComposerMutationResult: Equatable, Sendable {
  case updated(WorkspaceTabID)
  case tabNotFound(WorkspaceTabID)
  case commentNotFound(ComposerSourceCommentID)
  case invalidComment(WorkspaceTabComposerInvalidCommentReason)
}

public enum WorkspaceTabComposerInvalidCommentReason: Equatable, Sendable {
  case emptyCommentText
}

public struct RightSidebarTabState: Equatable, Sendable {
  public var activeMode: PanelModeID
  public var isVisible: Bool
  public var modeWidths: [PanelModeID: Double]

  public init(
    activeMode: PanelModeID = .files,
    isVisible: Bool = false,
    modeWidths: [PanelModeID: Double] = [:]
  ) {
    self.activeMode = activeMode
    self.isVisible = isVisible
    self.modeWidths = modeWidths
  }
}

public struct WorkspaceTabFocusState: Equatable, Sendable {
  public var selectedPaneContentID: PaneContentID?
  public var lastFocusedTerminalLikePaneContentID: PaneContentID?
  public var focusHistory: [PaneContentID]

  public init(
    selectedPaneContentID: PaneContentID? = nil,
    lastFocusedTerminalLikePaneContentID: PaneContentID? = nil,
    focusHistory: [PaneContentID] = []
  ) {
    self.selectedPaneContentID = selectedPaneContentID
    self.lastFocusedTerminalLikePaneContentID = lastFocusedTerminalLikePaneContentID
    self.focusHistory = focusHistory
  }
}

public enum WorkspaceTabCreateResult: Equatable, Sendable {
  case created(WorkspaceTabID)
}

public enum WorkspaceTabReorderResult: Equatable, Sendable {
  case reordered(WorkspaceTabID)
  case unchanged
  case notFound(WorkspaceTabID)
}

public enum WorkspaceTabSelectResult: Equatable, Sendable {
  case selected(WorkspaceTabID)
  case notFound(WorkspaceTabID)
}

public enum WorkspaceTabRenameResult: Equatable, Sendable {
  case renamed(WorkspaceTabID)
  case invalidTitle
  case notFound(WorkspaceTabID)
}

public enum WorkspaceTabCloseResult: Equatable, Sendable {
  case closed(selectedTabID: WorkspaceTabID)
  case lastTabRejected
  case notFound(WorkspaceTabID)
}

public struct TerminalPaneLocation: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var paneTitle: String
  public var titleSource: TerminalTitleSource
  public var hasUserTitleOverride: Bool
  public var requestedCWD: String
  public var reportedCWD: String?
  public var effectiveCWD: String
  public var isSelected: Bool

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    paneTitle: String,
    titleSource: TerminalTitleSource,
    hasUserTitleOverride: Bool,
    requestedCWD: String,
    reportedCWD: String?,
    effectiveCWD: String,
    isSelected: Bool
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.paneTitle = paneTitle
    self.titleSource = titleSource
    self.hasUserTitleOverride = hasUserTitleOverride
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.effectiveCWD = effectiveCWD
    self.isSelected = isSelected
  }
}

public struct WorkspaceTabIDGenerator: Sendable {
  private var nextIndex: Int
  private let makeID: @Sendable (Int) -> WorkspaceTabID

  public init(makeID: @escaping @Sendable (Int) -> WorkspaceTabID) {
    self.nextIndex = 1
    self.makeID = makeID
  }

  public static func deterministic(prefix: String) -> WorkspaceTabIDGenerator {
    WorkspaceTabIDGenerator { index in
      WorkspaceTabID("\(prefix)-\(index)")
    }
  }

  public static func uuid() -> WorkspaceTabIDGenerator {
    WorkspaceTabIDGenerator { _ in
      WorkspaceTabID(UUID().uuidString)
    }
  }

  public mutating func nextID() -> WorkspaceTabID {
    let id = makeID(nextIndex)
    nextIndex += 1
    return id
  }

  public mutating func advance(toNextIndex minimumNextIndex: Int) {
    nextIndex = max(nextIndex, minimumNextIndex)
  }
}

/// Shells often title themselves `user@host:path` (oh-my-zsh, Debian bash).
/// The user and host add nothing inside a pane, so only the folder is shown.
enum ShellTitleFormatter {
  static func displayTitle(_ title: String) -> String {
    guard let at = title.firstIndex(of: "@"), at != title.startIndex,
      let colon = title[at...].firstIndex(of: ":"),
      !title[..<colon].contains(where: \.isWhitespace)
    else { return title }
    let path = title[title.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    guard path.hasPrefix("~") || path.hasPrefix("/") else { return title }
    guard path != "~", path != "/" else { return path }
    let folder = (path as NSString).lastPathComponent
    return folder.isEmpty ? title : folder
  }
}
