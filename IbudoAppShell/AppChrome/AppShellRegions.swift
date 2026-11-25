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
      .frame(maxWidth: .infinity)

      Button {
        _ = model.createTab(dispatch: dispatchAction)
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 16))
          .foregroundStyle(IbudoTheme.accent)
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
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

struct TitlebarWorkspaceNavigationView: View {
  let workspaceSwitcherModel: WorkspaceSwitcherModel
  let workspaceTabStripModel: WorkspaceTabStripModel
  let dispatchWorkspaceAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult

  var workspaceGraphID: UUID?
  var dispatchRemoteWorkspaceAction:
    ((WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)?
  var onDragCancelled: (WorkspaceID, WorkspaceTabDragCancellation) -> Void = { _, _ in }

  var body: some View {
    HStack(spacing: 0) {
      WorkspaceSwitcherView(
        model: workspaceSwitcherModel,
        dispatchRemoteAction: dispatchRemoteWorkspaceAction,
        dispatchAction: dispatchWorkspaceAction
      )

      WorkspaceTabStripView(
        model: workspaceTabStripModel,
        dispatchAction: dispatchWorkspaceTabAction,
        leadingInset: 0,
        onDragCancelled: { onDragCancelled(workspaceSwitcherModel.selectedWorkspaceID, $0) }
      )
      .id(workspaceGraphID)
    }
    .frame(height: AppChromeStyle.tabStripHeight)
  }
}

struct WorkspaceTabButton: View {
  let tab: WorkspaceTabStripItem
  let isOnlyTab: Bool
  let selectTab: () -> Void
  let closeTab: () -> Void
  weak var dragOwner: WorkspaceTabDragScrollView?
  @State private var isHovered = false

  var body: some View {
    let chrome = WorkspaceTabChromeDescriptor(isSelected: tab.isSelected)
    let closeChrome = WorkspaceTabCloseChromeDescriptor(
      isHovered: isHovered,
      isOnlyTab: isOnlyTab
    )
    let width = AppChromeStyle.workspaceTabButtonWidth(
      title: tab.title,
      reservesCloseSlot: closeChrome.reservesSlot
    )

    ZStack(alignment: .leading) {
      Button(action: selectTab) {
        Text(tab.title)
          .font(
            AppChromeStyle.labelFont(
              size: AppChromeStyle.workspaceTabTitleFontSize
            )
          )
          .foregroundStyle(
            tab.isSelected
              ? AppChromeStyle.selectedText
              : AppChromeStyle.secondaryText
          )
          .lineLimit(1)
          .padding(.horizontal, closeChrome.reservesSlot ? 26 : 8)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      }
      .buttonStyle(.plain)
      .contentShape(Rectangle())
      .overlay {
        if let dragOwner {
          WorkspaceTabDragHandle(tab: tab, owner: dragOwner, select: selectTab)
            .accessibilityHidden(true)
        }
      }

      if closeChrome.reservesSlot {
        if closeChrome.showsSymbol {
          Button(action: closeTab) {
            Image(systemName: "xmark")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(width: 14, height: 14)
              .contentShape(Rectangle())
              .padding(.horizontal, 8)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close \(tab.title)")
        } else {
          Color.clear
            .frame(width: 14, height: 14)
        }
      }
    }
    .frame(
      width: width
    )
    .frame(height: AppChromeStyle.tabStripHeight)
    .background(
      chrome.hasBackground
        ? AppChromeStyle.selectedTabFill
        : Color.clear
    )
    .overlay(alignment: .top) {
      if chrome.hasActiveHairline {
        Rectangle()
          .fill(AppChromeStyle.selectedText)
          .frame(height: AppChromeStyle.workspaceTabActiveHairlineHeight)
      }
    }
    .contentShape(Rectangle())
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
            .font(.system(size: 17, weight: .medium))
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
  let dispatchGitRemoteSyncAction: GitPanelRemoteSyncDispatch
  let updateGitCommitDraft: (String) -> Void
  let updateGitPanelInteraction: (GitPanelInteraction) -> Void
  let dispatchSnippetAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let refreshSnippets: () -> Void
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

  private var gitDiffContext: GitFocusedRepoContext? {
    guard case .resolved(let context) = gitState else { return nil }
    return context
  }

  var body: some View {
    VStack(spacing: 0) {
      if unavailable && activeMode.id != .activity {
        ContentUnavailableView(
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
        GitPanelView(
          model: gitPanelSectionCache.model(state: gitState, transient: gitTransient),
          dispatch: dispatchGitAction,
          diffContext: gitDiffContext,
          diffProvider: gitSidebarDiffProvider,
          sourceComments: sourceComments,
          currentActionContext: currentActionContext,
          dispatchBranchAction: dispatchGitBranchAction,
          dispatchRemoteSyncAction: dispatchGitRemoteSyncAction,
          updateCommitDraft: updateGitCommitDraft,
          updateInteraction: updateGitPanelInteraction
        )
        .id(gitTransient.ownerRepositoryKey)
      } else if sidebarPresentation.rendersSnippetsPanel(activeMode: activeMode.id) {
        SnippetsPanelView(
          model: snippetsModel,
          state: $snippetsState,
          dispatch: dispatchSnippetAction,
          refresh: refreshSnippets,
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
          allowsViewerActions: allowsViewerActions, unavailableActions: unavailableActions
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
    .background(AppChromeStyle.regionSunkenFill)
  }
}

struct StatusBarView: View {
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor?
  let selectMode: (RightSidebarModeDescriptor) -> Void
  var leaderKeyIsPending: () -> Bool = { false }
  var sessionLayoutUnsaved: () -> Bool = { false }
  var imagePasteProgress: () -> ImagePasteProgress = { ImagePasteProgress() }
  var isComposerVisible = false
  var sourceCommentCount = 0

  var body: some View {
    HStack(spacing: 10) {
      if !isComposerVisible && sourceCommentCount > 0 {
        Label(
          sourceCommentCount == 1 ? "1 comment" : "\(sourceCommentCount) comments",
          systemImage: "text.bubble"
        )
        .monospacedDigit()
        .fixedSize()
        .help("Source comments saved in the selected tab")
        .accessibilityIdentifier("status-source-comments-count")
      }

      if sessionLayoutUnsaved() {
        Label("Workspace layout not saved", systemImage: "exclamationmark.triangle")
          .foregroundStyle(IbudoTheme.accent)
          .help("Relaunch Ibudo to resume saving workspace layout.")
          .accessibilityIdentifier("status-session-layout-unsaved")
      }

      let progress = imagePasteProgress()
      if progress.isActive {
        ProgressView().controlSize(.mini)
        Text("Pastes: \(progress.running) running, \(progress.queued) queued")
          .accessibilityIdentifier("status-image-paste-progress")
      }
      if leaderKeyIsPending() {
        Image(systemName: "keyboard.badge.ellipsis")
          .foregroundStyle(IbudoTheme.accent)
          .accessibilityLabel("Leader key active; waiting for next key")
          .accessibilityIdentifier("status-leader-pending")
          .help("Leader key active; waiting for next key")
      }

      Spacer(minLength: 0)

      ForEach(modes) { mode in
        Button {
          selectMode(mode)
        } label: {
          Image(systemName: mode.symbolName)
            .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
            .foregroundStyle(
              isActive(mode) ? IbudoTheme.accent : AppChromeStyle.secondaryText
            )
            .frame(width: 22, height: AppChromeStyle.smallControlHeight)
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
    .accessibilityElement(children: .contain)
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
      .font(.system(size: 8, weight: .bold))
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
