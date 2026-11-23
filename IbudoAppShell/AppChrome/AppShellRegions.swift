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

      WorkspaceTabDragStrip(model: model, dispatchAction: dispatchAction, onDragCancelled: onDragCancelled)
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

  var onDragCancelled: (WorkspaceID, WorkspaceTabDragCancellation) -> Void = { _, _ in }

  var body: some View {
    HStack(spacing: 0) {
      WorkspaceSwitcherView(
        model: workspaceSwitcherModel,
        dispatchAction: dispatchWorkspaceAction
      )

      WorkspaceTabStripView(
        model: workspaceTabStripModel,
        dispatchAction: dispatchWorkspaceTabAction,
        leadingInset: 0,
        onDragCancelled: { onDragCancelled(workspaceSwitcherModel.selectedWorkspaceID, $0) }
      )
    }
    .frame(height: AppChromeStyle.tabStripHeight)
  }
}

struct WorkspaceSwitcherView: View {
  let model: WorkspaceSwitcherModel
  let dispatchAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  @State private var state = WorkspaceSwitcherViewState()
  @State private var isHovered = false
  @State private var renameItem: WorkspaceSwitcherItem?
  @State private var renameText = ""

  init(
    model: WorkspaceSwitcherModel,
    dispatchAction: @escaping (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
  }

  var body: some View {
    let selectedItem = model.selectedItem
    let width = AppChromeStyle.workspaceSwitcherButtonWidth(model: model)

    Button {
      state.isPopoverPresented.toggle()
    } label: {
      HStack(spacing: AppChromeStyle.workspaceSwitcherItemSpacing) {
        if let selectedItem {
          Text("\(selectedItem.index)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .frame(
              width: AppChromeStyle.workspaceSwitcherIndexWidth,
              height: AppChromeStyle.workspaceSwitcherIndexWidth
            )
            .background(AppChromeStyle.disabledControlFill)
            .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

          Text(selectedItem.name)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Text("Workspace")
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        Image(systemName: "chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .frame(width: AppChromeStyle.workspaceSwitcherChevronWidth)
      }
      .font(AppChromeStyle.labelFont(size: 12))
      .foregroundStyle(AppChromeStyle.primaryText)
      .padding(.horizontal, AppChromeStyle.workspaceSwitcherHorizontalPadding)
      .frame(
        width: width,
        height: AppChromeStyle.tabStripHeight
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(isHovered ? AppChromeStyle.selectedTabFill : Color.clear)
    .onHover { isHovered = $0 }
    .pointingHandCursor()
    .popover(isPresented: $state.isPopoverPresented, arrowEdge: .bottom) {
      WorkspaceSwitcherMenu(
        items: model.items,
        select: { item in
          let result = model.selectWorkspace(item.id) { request in
            dispatchAction(request, .none)
          }
          state.finishSelect(result)
        },
        rename: { item in
          renameItem = item
          renameText = item.name
          state.beginRename(item)
        },
        delete: { item in
          dispatchDelete(item.id, confirmation: .none)
        },
        create: {
          let result = model.createWorkspace { request in
            dispatchAction(request, .none)
          }
          state.finishCreate(result)
        },
        dismiss: { state.isPopoverPresented = false }
      )
    }
    .sheet(item: $renameItem) { item in
      VStack(spacing: 12) {
        TextField("Workspace name", text: $renameText)
          .textFieldStyle(.roundedBorder)

        HStack {
          Spacer(minLength: 0)
          Button("Cancel") {
            state.cancelRename()
            renameItem = nil
          }
          .keyboardShortcut(.cancelAction)
          Button("Rename") {
            submitRename(item)
          }
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
      .frame(width: 280)
    }
    .sheet(item: $state.confirmation) { pending in
      VStack(spacing: 12) {
        Text(pending.prompt.title)
          .font(AppChromeStyle.titleFont(size: 13))
        Text(pending.prompt.message)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .multilineTextAlignment(.center)

        HStack {
          Button("Cancel") {
            state.confirmation = nil
          }
          .keyboardShortcut(.cancelAction)
          Spacer(minLength: 0)
          Button("Delete") {
            dispatchDelete(
              pending.workspaceID,
              confirmation: .confirmed(pending.prompt.id)
            )
          }
        }
      }
      .padding(16)
      .frame(width: 300)
    }
  }

  private func submitRename(_ item: WorkspaceSwitcherItem) {
    let result = model.renameWorkspace(item.id, name: renameText) { request in
      dispatchAction(request, .none)
    }
    if result != nil {
      state.finishRename(result)
    }
    if state.renamingWorkspaceID == nil {
      renameItem = nil
    }
  }

  private func dispatchDelete(
    _ id: WorkspaceID,
    confirmation dispatchConfirmation: ActionDispatchConfirmation
  ) {
    let result = model.deleteWorkspace(
      id,
      confirmation: dispatchConfirmation,
      dispatch: dispatchAction
    )

    state.finishDelete(workspaceID: id, result: result)
  }
}

/// Arrow keys and Tab move the highlight, Return activates it; "Create Workspace" is the last entry.
private struct WorkspaceSwitcherMenu: View {
  let items: [WorkspaceSwitcherItem]
  let select: (WorkspaceSwitcherItem) -> Void
  let rename: (WorkspaceSwitcherItem) -> Void
  let delete: (WorkspaceSwitcherItem) -> Void
  let create: () -> Void
  let dismiss: () -> Void
  @State private var highlightedIndex = 0
  @FocusState private var isFocused: Bool

  private var createIndex: Int { items.count }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        WorkspaceSwitcherRow(
          item: item,
          isHighlighted: index == highlightedIndex,
          select: { select(item) },
          rename: { rename(item) },
          delete: { delete(item) }
        )
        .onHover { if $0 { highlightedIndex = index } }
      }

      Divider()

      Button(action: create) {
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Image(systemName: "plus")
          Text("Create Workspace")
          Spacer(minLength: 0)
        }
        .frame(height: AppChromeStyle.workspaceSwitcherRowHeight)
        .background(
          highlightedIndex == createIndex ? AppChromeStyle.selectedTabFill : Color.clear,
          in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 8)
      .pointingHandCursor()
      .onHover { if $0 { highlightedIndex = createIndex } }
    }
    .padding(.vertical, 6)
    .frame(width: AppChromeStyle.workspaceSwitcherPopoverWidth)
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onAppear {
      highlightedIndex = items.firstIndex(where: \.isSelected) ?? 0
      isFocused = true
    }
    .onKeyPress(keys: [.downArrow, .upArrow, .tab, KeyEquivalent("\u{19}")], phases: .down) { press in
      let backward = press.key == .upArrow || press.key == KeyEquivalent("\u{19}")
        || press.modifiers.contains(.shift)
      let count = items.count + 1
      highlightedIndex = (highlightedIndex + (backward ? count - 1 : 1)) % count
      return .handled
    }
    .onKeyPress(.return) {
      if items.indices.contains(highlightedIndex) {
        select(items[highlightedIndex])
      } else {
        create()
      }
      return .handled
    }
    .onKeyPress(.escape) {
      dismiss()
      return .handled
    }
  }
}

private struct WorkspaceSwitcherRow: View {
  let item: WorkspaceSwitcherItem
  let isHighlighted: Bool
  let select: () -> Void
  let rename: () -> Void
  let delete: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Button(action: select) {
        HStack(spacing: 8) {
          Text("\(item.index)")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .frame(width: 18, alignment: .trailing)
          Text(item.name)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          if item.isSelected {
            Image(systemName: "checkmark")
              .font(.system(size: 10, weight: .semibold))
          }
        }
        .frame(maxWidth: .infinity, minHeight: AppChromeStyle.workspaceSwitcherRowHeight)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Select \(item.name)")
      .pointingHandCursor()

      if !item.isDefault {
        Button(action: rename) {
          Image(systemName: "pencil")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rename \(item.name)")
        .pointingHandCursor()

        Button(action: delete) {
          Image(systemName: "trash")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(item.name)")
        .pointingHandCursor()
      }
    }
    .font(AppChromeStyle.labelFont(size: 12))
    .foregroundStyle(item.isSelected ? AppChromeStyle.selectedText : AppChromeStyle.primaryText)
    .padding(.horizontal, 4)
    .background(
      isHighlighted ? AppChromeStyle.selectedTabFill : Color.clear,
      in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
    )
    .padding(.horizontal, 4)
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
  @State private var gitPanelSectionCache = GitPanelSectionProjectionCache()

  private var gitDiffContext: GitFocusedRepoContext? {
    guard case .resolved(let context) = gitState else { return nil }
    return context
  }

  var body: some View {
    VStack(spacing: 0) {
      if sidebarPresentation.rendersFilesPanel(activeMode: activeMode.id) {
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
      } else if sidebarPresentation.rendersSnippetsPanel(activeMode: activeMode.id) {
        SnippetsPanelView(
          model: snippetsModel,
          state: $snippetsState,
          dispatch: dispatchSnippetAction,
          refresh: refreshSnippets
        )
      } else if sidebarPresentation.isVisible && sidebarPresentation.activeMode == .ports
        && activeMode.id == .ports
      {
        PortsPanelView(controller: portsPanelController)
      } else if sidebarPresentation.rendersActivityPanel(
        activeMode: activeMode.id)
      {
        ActivityDiagnosticsPanelView(makeController: makeDiagnosticsController)
      } else if sidebarPresentation.rendersSSHPanel(activeMode: activeMode.id) {
        SSHProfilesPanelView(
          model: sshModel,
          state: sshState,
          context: currentActionContext,
          dispatch: dispatchSSHAction,
          dispatchAsync: dispatchAsyncSSHAction,
          refresh: refreshSSHProfiles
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
