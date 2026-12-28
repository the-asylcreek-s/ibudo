import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

struct RegionLabel: View {
  let title: String
  let detail: String?
  var iconName: String?

  var body: some View {
    HStack(spacing: 8) {
      if let iconName {
        Image(systemName: iconName)
          .foregroundStyle(IbudoTheme.accent)
      }

      Text(title)
        .foregroundStyle(AppChromeStyle.secondaryText)

      Spacer(minLength: 0)

      if let detail {
        Text(detail)
          .foregroundStyle(IbudoTheme.accent)
      }
    }
    .font(AppChromeStyle.labelFont(size: 11, weight: .medium))
  }
}

struct WorkspaceTabStripView: View {
  let model: WorkspaceTabStripModel
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let leadingInset: CGFloat
  let onDragCancelled: (WorkspaceTabDragCancellation) -> Void

  init(
    model: WorkspaceTabStripModel,
    dispatchAction: @escaping (ActionRequest) -> ActionDispatchResult,
    leadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth,
    onDragCancelled: @escaping (WorkspaceTabDragCancellation) -> Void = { _ in }
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
    self.leadingInset = leadingInset
    self.onDragCancelled = onDragCancelled
  }

  var body: some View {
    HStack(spacing: 0) {
      Color.clear
        .frame(width: leadingInset)

      WorkspaceTabDragStrip(
        model: model, dispatchAction: dispatchAction, onDragCancelled: onDragCancelled
      )
      .frame(minWidth: 0, maxWidth: AppChromeStyle.workspaceTabStripWidth(model))

      Button {
        _ = model.createTab(dispatch: dispatchAction)
      } label: {
        Image(systemName: "plus")
          .font(IbudoTheme.iconFont(size: 11, weight: .medium))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .frame(
            width: AppChromeStyle.workspaceTabAddButtonWidth,
            height: AppChromeStyle.tabStripHeight
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("New tab")
      .pointingHandCursor()
    }
    .frame(height: AppChromeStyle.tabStripHeight)
  }
}

/// What the status bar needs, beyond the window tab strip, to switch workspaces.
public struct WorkspaceNavigationInputs {
  let switcherModel: @MainActor () -> WorkspaceSwitcherModel
  let dispatchWorkspaceAction:
    @MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchRemoteWorkspaceAction:
    (@MainActor (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)?
  let onTabDragCancelled: @MainActor (WorkspaceID, WorkspaceTabDragCancellation) -> Void
  let renameIntent: WorkspaceRenameIntentState?
  let onSwitcherClosed: (@MainActor () -> Void)?

  public init(
    switcherModel: @escaping @MainActor () -> WorkspaceSwitcherModel,
    dispatchWorkspaceAction: @escaping @MainActor (ActionRequest, ActionDispatchConfirmation)
      -> ActionDispatchResult,
    dispatchRemoteWorkspaceAction: (@MainActor (WorkspaceSwitcherAction, ActionDispatchConfirmation)
      -> ActionDispatchResult)? = nil,
    renameIntent: WorkspaceRenameIntentState? = nil,
    onSwitcherClosed: (@MainActor () -> Void)? = nil,
    onTabDragCancelled: @escaping @MainActor (WorkspaceID, WorkspaceTabDragCancellation) -> Void
  ) {
    self.switcherModel = switcherModel
    self.dispatchWorkspaceAction = dispatchWorkspaceAction
    self.dispatchRemoteWorkspaceAction = dispatchRemoteWorkspaceAction
    self.renameIntent = renameIntent
    self.onSwitcherClosed = onSwitcherClosed
    self.onTabDragCancelled = onTabDragCancelled
  }
}

struct StatusBarWorkspaceNavigationView: View {
  let workspaceSwitcherModel: WorkspaceSwitcherModel
  let workspaceTabStripModel: WorkspaceTabStripModel
  let dispatchWorkspaceAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult

  var workspaceGraphID: UUID?
  var dispatchRemoteWorkspaceAction:
    ((WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)?
  var onDragCancelled: (WorkspaceID, WorkspaceTabDragCancellation) -> Void = { _, _ in }
  var renameIntent: WorkspaceRenameIntentState?
  var onSwitcherClosed: (() -> Void)?
  var isCommandPaletteOpen = false

  var body: some View {
    HStack(spacing: 4) {
      WorkspaceSwitcherView(
        model: workspaceSwitcherModel,
        dispatchRemoteAction: dispatchRemoteWorkspaceAction,
        renameIntent: renameIntent,
        onMenuClosed: onSwitcherClosed,
        isCommandPaletteOpen: isCommandPaletteOpen,
        dispatchAction: dispatchWorkspaceAction
      )

      WorkspaceTabStripView(
        model: workspaceTabStripModel,
        dispatchAction: dispatchWorkspaceTabAction,
        leadingInset: 0,
        onDragCancelled: { onDragCancelled(workspaceSwitcherModel.selectedWorkspaceID, $0) }
      )
      .id(workspaceGraphID)
      .overlay(alignment: .leading) {
        SeparatorLine(axis: .vertical).padding(.vertical, IbudoTheme.scaled(7))
      }
    }
    .frame(height: AppChromeStyle.tabStripHeight)
  }
}

struct WorkspaceTabButton: View {
  let tab: WorkspaceTabStripItem
  let selectTab: () -> Void
  weak var dragOwner: WorkspaceTabDragScrollView?
  /// Floating bar: capsule hover fill. The strip draws the selection marker behind all tabs.
  var floating = false
  @State private var isHovered = false

  var body: some View {
    Button(action: selectTab) {
      HStack(spacing: AppChromeStyle.workspaceTabItemSpacing) {
        Text("\(tab.index)")
          .foregroundStyle(AppChromeStyle.tertiaryText)
        Text(tab.title)
          .foregroundStyle(
            tab.isSelected ? AppChromeStyle.selectedText : AppChromeStyle.secondaryText)
          .truncationMode(.tail)
          .frame(width: AppChromeStyle.statusBarTitleWidth(tab.title), alignment: .leading)
      }
      .font(AppChromeStyle.labelFont(size: AppChromeStyle.workspaceTabTitleFontSize))
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .buttonStyle(.plain)
    .contentShape(Rectangle())
    .overlay {
      if let dragOwner {
        WorkspaceTabDragHandle(tab: tab, owner: dragOwner, select: selectTab)
          .accessibilityHidden(true)
      }
    }
    .frame(width: AppChromeStyle.workspaceTabButtonWidth(index: tab.index, title: tab.title))
    .frame(height: AppChromeStyle.tabStripHeight)
    .background {
      if floating {
        if isHovered {
          Capsule().fill(AppChromeStyle.selectedTabFill).padding(.vertical, IbudoTheme.scaled(2))
        }
      } else if isHovered {
        AppChromeStyle.selectedTabFill
      }
    }
    .accessibilityLabel(tab.title)
    .onHover { isHovered = $0 }
    .pointingHandCursor()
  }
}

private struct PointingHandCursorModifier: ViewModifier {
  func body(content: Content) -> some View {
    content.onHover { isHovering in
      guard AppChromeStyle.interactiveControlsUsePointingHandCursor else {
        return
      }
      if isHovering {
        NSCursor.pointingHand.push()
      } else {
        NSCursor.pop()
      }
    }
  }
}

extension View {
  func pointingHandCursor() -> some View {
    modifier(PointingHandCursorModifier())
  }
}

struct PaneCanvasView: View {
  let surface: BonsplitWorkspaceTabSurface?
  let composerReservedHeight: CGFloat

  init(
    surface: BonsplitWorkspaceTabSurface? = nil,
    composerReservedHeight: CGFloat = AppChromeStyle.composerHeight
  ) {
    self.surface = surface
    self.composerReservedHeight = composerReservedHeight
  }

  var body: some View {
    Group {
      if let surface {
        BonsplitPaneLayoutView(surface: surface)
      } else {
        VStack(spacing: 8) {
          Image(systemName: "square.grid.3x3.fill")
            .font(IbudoTheme.iconFont(size: 17, weight: .medium))
            .foregroundStyle(IbudoTheme.accent)

          Text("main body")
            .font(AppChromeStyle.titleFont(size: 13))
            .foregroundStyle(AppChromeStyle.secondaryText)

          Text("pane/split region only")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 520)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.bottom, composerReservedHeight)
    .background(AppChromeStyle.regionSunkenFill)
  }
}

struct RightSidebarView: View {
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor
  let sidebarPresentation: RightSidebarPresentationState
  let isInspectorPresented: Bool
  let fileTreeModel: FileTreePanelModel
  @Binding var fileTreeState: FileTreePanelViewState
  let selectFileTreeEntry: (FileTreeEntryID?) -> Void
  let updateFileTreeSearchQuery: (FileTreePanelSearchIdentity, FileSearchQuery) -> Void
  let gitState: GitFocusedRepoPanelState
  var gitSidebarDiffProvider: GitSidebarDiffProvider = .unavailable
  var sourceComments: [ComposerSourceComment] = []
  let gitTransient: GitPanelTransientState
  let snippetsModel: SnippetsPanelModel
  let sshModel: SSHProfilesPanelModel
  let sshState: SSHProfilesPanelState
  let currentActionContext: () -> ActionContextSnapshot
  @Binding var snippetsState: SnippetsPanelState
  let dispatchFileTreeAction: (ActionRequest) -> ActionDispatchResult
  let dispatchGitAction: (ActionRequest) -> ActionDispatchResult
  let dispatchGitBranchAction: GitBranchPickerDispatch
  let updateGitCommitDraft: (String) -> Void
  let updateGitPanelInteraction: (GitPanelInteraction) -> Void
  let dispatchSnippetAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchSSHAction:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchAsyncSSHAction: SSHProfilesPanelAsyncActionDispatch
  let refreshSSHProfiles: () -> Void
  let portsPanelController: PortsPanelController
  let makeDiagnosticsController: () -> ActivityDiagnosticsPanelController
  var unavailable = false
  var unavailableActions: Set<ActionID> = []
  var allowsViewerActions = true
  var workspaceActivityController: ActivityDiagnosticsPanelController?
  @State private var gitPanelSectionCache = GitPanelSectionProjectionCache()

  var body: some View {
    ZStack {
      panelContent
        .id(activeMode.id)
        .transition(.opacity)
    }
    .chromeAnimation(value: activeMode.id)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }

  private var panelContent: some View {
    VStack(spacing: 0) {
      if unavailable && activeMode.id != .activity {
        ThemedUnavailableView(
          "\(activeMode.label) unavailable", systemImage: activeMode.symbolName)
      } else if sidebarPresentation.rendersFilesPanel(activeMode: activeMode.id) {
        FileTreePanelView(
          model: fileTreeModel,
          state: $fileTreeState,
          dispatch: dispatchFileTreeAction,
          selectEntry: selectFileTreeEntry,
          updateSearchQuery: updateFileTreeSearchQuery
        )
      } else if sidebarPresentation.rendersGitPanel(activeMode: activeMode.id) {
        // Ages such as "5m" go on counting while nothing else in the panel changes.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
          GitPanelView(
            model: gitPanelSectionCache.model(state: gitState, transient: gitTransient),
            dispatch: dispatchGitAction,
            diffContext: gitState.diffContext,
            diffProvider: gitSidebarDiffProvider,
            sourceComments: sourceComments,
            currentActionContext: currentActionContext,
            dispatchBranchAction: dispatchGitBranchAction,
            updateCommitDraft: updateGitCommitDraft,
            updateInteraction: updateGitPanelInteraction
          )
          .id(gitTransient.ownerRepositoryKey)
        }
      } else if sidebarPresentation.rendersSnippetsPanel(activeMode: activeMode.id) {
        SnippetsPanelView(
          model: snippetsModel,
          state: $snippetsState,
          dispatch: dispatchSnippetAction,
          allowsPaste: allowsViewerActions, unavailableActions: unavailableActions
        )
      } else if sidebarPresentation.isVisible && sidebarPresentation.activeMode == .ports
        && activeMode.id == .ports
      {
        PortsPanelView(controller: portsPanelController)
      } else if sidebarPresentation.rendersActivityPanel(
        activeMode: activeMode.id)
      {
        ActivityDiagnosticsPanelView(
          makeController: {
            if allowsViewerActions { return makeDiagnosticsController() }
            return workspaceActivityController ?? ActivityDiagnosticsPanelController()
          },
          unavailable: unavailable,
          makeViewerDiagnostics: allowsViewerActions ? nil : makeDiagnosticsController
        )
      } else if sidebarPresentation.rendersSSHPanel(activeMode: activeMode.id) {
        SSHProfilesPanelView(
          model: sshModel,
          state: sshState,
          context: currentActionContext,
          dispatch: dispatchSSHAction,
          dispatchAsync: dispatchAsyncSSHAction,
          refresh: refreshSSHProfiles,
          allowsCredentialActions: allowsViewerActions, unavailableActions: unavailableActions
        )
      } else {
        Spacer(minLength: 0)

        Text(activeMode.unavailableTitle)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .multilineTextAlignment(.center)

        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// What both bottom bars show: workspace navigation, the inbox, the composer and the sidebars.
struct BottomBarContent {
  var workspaceNavigation: StatusBarWorkspaceNavigationView?
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor?
  let selectMode: (RightSidebarModeDescriptor) -> Void
  var isComposerVisible = false
  var sourceCommentCount = 0
  var toggleComposer: (() -> Void)?
  var paneAttention: PaneAttentionInputs?
}

struct StatusBarView: View {
  let content: BottomBarContent
  /// Too narrow for words beside the bell: they would push the bar wider than the window.
  @State private var isNarrow = false

  private var workspaceNavigation: StatusBarWorkspaceNavigationView? { content.workspaceNavigation }
  private var modes: [RightSidebarModeDescriptor] { content.modes }
  private var activeMode: RightSidebarModeDescriptor? { content.activeMode }
  private var isComposerVisible: Bool { content.isComposerVisible }
  private var sourceCommentCount: Int { content.sourceCommentCount }
  private var toggleComposer: (() -> Void)? { content.toggleComposer }
  private var paneAttention: PaneAttentionInputs? { content.paneAttention }

  var body: some View {
    let words = paneAttention == nil ? nil : BellStore.shared.words
    let wordsFloat = isNarrow || words?.wraps == true
    HStack(spacing: 10) {
      if let workspaceNavigation {
        workspaceNavigation
          .padding(.leading, -AppChromeStyle.innerPadding)
      }

      Spacer(minLength: 0)

      if let paneAttention {
        HStack(spacing: 6) {
          if let words, !wordsFloat {
            CappedWidth(maximum: BellWordsView.maxWidth, shrinks: true) {
              BellWordsView(words: words, showsSpinner: true)
            }
            .transition(ChromeMotion.fade)
          }
          PaneAttentionBellButton(inbox: paneAttention.inbox(), reveal: paneAttention.reveal)
        }
        .chromeAnimation(value: words)
      }

      if let toggleComposer {
        Button(action: toggleComposer) {
          HStack(spacing: 3) {
            Image(systemName: "pencil.and.scribble")
              .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
            if sourceCommentCount > 0 {
              Text("\(sourceCommentCount)")
                .monospacedDigit()
                .contentTransition(.numericText())
                .transition(.opacity)
                .accessibilityIdentifier("status-source-comments-count")
            }
          }
          .foregroundStyle(isComposerVisible ? IbudoTheme.accent : AppChromeStyle.secondaryText)
          .chromeAnimation(value: sourceCommentCount)
          .chromeAnimation(value: isComposerVisible)
          .frame(minWidth: IbudoTheme.scaled(22), minHeight: AppChromeStyle.smallControlHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(composerHelp)
        .accessibilityLabel(composerHelp)
        .accessibilityIdentifier("status-composer-toggle")
        .layoutPriority(1)
        .pointingHandCursor()
      }

      ForEach(modes) { mode in
        Button {
          content.selectMode(mode)
        } label: {
          Image(systemName: mode.symbolName)
            .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
            .foregroundStyle(
              isActive(mode) ? IbudoTheme.accent : AppChromeStyle.secondaryText
            )
            .chromeAnimation(value: isActive(mode))
            .frame(width: IbudoTheme.scaled(22), height: AppChromeStyle.smallControlHeight)
        }
        .buttonStyle(.plain)
        .help(mode.label)
        .accessibilityLabel(mode.label)
        .accessibilityIdentifier("status-sidebar-\(mode.id.rawValue)")
        .layoutPriority(1)
        .pointingHandCursor()
      }
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.secondaryText)
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .frame(height: AppChromeStyle.statusBarHeight)
    .background(AppChromeStyle.activityFill)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
    .onGeometryChange(for: Bool.self) { [width = IbudoTheme.scaled(640)] in
      $0.size.width < width
    } action: { isNarrow = $0 }
    // A sentence sits above the bar: a taller bar would resize the terminals. It hangs from a
    // zero-height line on the top edge, as an alignment guide does not apply from inside a group.
    .overlay(alignment: .top) {
      Color.clear.frame(height: 0).overlay(alignment: .bottomTrailing) {
        Group {
          if let words, wordsFloat {
            BellWordsBubble(words: words, showsSpinner: true)
              .frame(maxWidth: BellWordsView.maxWidth, alignment: .trailing)
              .padding(.trailing, AppChromeStyle.innerPadding)
              .padding(.bottom, 4)
              .allowsHitTesting(false)
              .transition(ChromeMotion.fade)
          }
        }
        .chromeAnimation(value: words)
      }
    }
    .accessibilityElement(children: .contain)
  }

  private var composerHelp: String {
    let action = isComposerVisible ? "Hide composer" : "Show composer"
    switch sourceCommentCount {
    case 0: return action
    case 1: return "\(action) · 1 comment"
    default: return "\(action) · \(sourceCommentCount) comments"
    }
  }

  private func isActive(_ mode: RightSidebarModeDescriptor) -> Bool {
    guard let activeMode else {
      return false
    }

    return activeMode.id == mode.id
  }
}

struct BreadcrumbDivider: View {
  var body: some View {
    Image(systemName: "chevron.right")
      .font(IbudoTheme.iconFont(size: 8, weight: .bold))
      .foregroundStyle(AppChromeStyle.tertiaryText)
  }
}

enum ResizeHandleAxis {
  case horizontal
  case vertical
}

struct ResizeHandle: View {
  let axis: ResizeHandleAxis

  var body: some View {
    Rectangle()
      .fill(AppChromeStyle.separator)
      .frame(
        maxWidth: axis == .vertical
          ? AppChromeStyle.resizeHandleWidth : .infinity,
        maxHeight: axis == .horizontal
          ? AppChromeStyle.resizeHandleHeight : .infinity
      )
  }
}

enum SeparatorAxis {
  case horizontal
  case vertical
}

struct SeparatorLine: View {
  let axis: SeparatorAxis

  var body: some View {
    Rectangle()
      .fill(AppChromeStyle.separator)
      .frame(
        maxWidth: axis == .vertical ? 1 : .infinity,
        maxHeight: axis == .horizontal ? 1 : .infinity
      )
  }
}
