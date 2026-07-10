import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI

public typealias ComposerFocusTraceRecorder =
  @MainActor @Sendable ([String: RuntimeTraceAttributeValue], RuntimeTraceStatus) -> Void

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

  init(
    model: WorkspaceTabStripModel,
    dispatchAction: @escaping (ActionRequest) -> ActionDispatchResult,
    leadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth
  ) {
    self.model = model
    self.dispatchAction = dispatchAction
    self.leadingInset = leadingInset
  }

  var body: some View {
    HStack(spacing: 0) {
      Color.clear
        .frame(width: leadingInset)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          ForEach(model.tabs) { tab in
            WorkspaceTabButton(
              tab: tab,
              isOnlyTab: model.tabs.count == 1,
              selectTab: {
                _ = model.selectTab(
                  tab.id,
                  dispatch: dispatchAction
                )
              },
              closeTab: {
                _ = model.closeTab(
                  tab.id,
                  dispatch: dispatchAction
                )
              }
            )
          }
        }
        .padding(
          .trailing,
          AppChromeStyle.workspaceTabStripHorizontalPadding
        )
        .padding(
          .vertical,
          AppChromeStyle.workspaceTabStripVerticalPadding
        )
      }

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

  var body: some View {
    HStack(spacing: 0) {
      WorkspaceSwitcherView(
        model: workspaceSwitcherModel,
        dispatchAction: dispatchWorkspaceAction
      )

      WorkspaceTabStripView(
        model: workspaceTabStripModel,
        dispatchAction: dispatchWorkspaceTabAction,
        leadingInset: 0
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
      VStack(spacing: 0) {
        ForEach(model.items) { item in
          WorkspaceSwitcherRow(
            item: item,
            select: {
              let result = model.selectWorkspace(item.id) { request in
                dispatchAction(request, .none)
              }
              state.finishSelect(result)
            },
            rename: {
              renameItem = item
              renameText = item.name
              state.beginRename(item)
            },
            delete: {
              dispatchDelete(item.id, confirmation: .none)
            }
          )
        }

        Divider()

        Button {
          let result = model.createWorkspace { request in
            dispatchAction(request, .none)
          }
          state.finishCreate(result)
        } label: {
          HStack(spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: "plus")
            Text("Create Workspace")
            Spacer(minLength: 0)
          }
          .frame(height: AppChromeStyle.workspaceSwitcherRowHeight)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .pointingHandCursor()
      }
      .padding(.vertical, 6)
      .frame(width: AppChromeStyle.workspaceSwitcherPopoverWidth)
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
          Button("Rename") {
            submitRename(item)
          }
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

private struct WorkspaceSwitcherRow: View {
  let item: WorkspaceSwitcherItem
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
    .padding(.horizontal, 8)
  }
}

private struct WorkspaceTabButton: View {
  let tab: WorkspaceTabStripItem
  let isOnlyTab: Bool
  let selectTab: () -> Void
  let closeTab: () -> Void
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
  let fileTreeModel: FileTreePanelModel
  @Binding var fileTreeState: FileTreePanelViewState
  let selectFileTreeEntry: (FileTreeEntryID?) -> Void
  let updateFileTreeSearchQuery: (FileTreePanelSearchIdentity, FileSearchQuery) -> Void
  let gitModel: GitPanelModel
  let snippetsModel: SnippetsPanelModel
  @Binding var snippetsState: SnippetsPanelState
  let dispatchFileTreeAction: (ActionRequest) -> ActionDispatchResult
  let dispatchGitAction: (ActionRequest) -> ActionDispatchResult
  let updateGitCommitDraft: (String) -> Void
  let updateGitPanelInteraction: (GitPanelInteraction) -> Void
  let dispatchSnippetAction: (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  let refreshSnippets: () -> Void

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
          model: gitModel,
          dispatch: dispatchGitAction,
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

struct ComposerDrawerView: View {
  enum Control {
    case toggleSize
    case clear
    case hide
    case send
  }

  let model: AppShellComposerModel
  let updateDraftBody: (String) -> Void
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let recordFocusTrace: ComposerFocusTraceRecorder
  let focusRequests: ComposerFocusRequestTracker
  @State private var inputFocused = false
  @State private var pendingFocusRequest: ComposerFocusRequestKey?

  private var draftBinding: Binding<String> {
    Binding(
      get: { model.draftBody },
      set: { bodyText in updateDraftBody(bodyText) }
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      ResizeHandle(axis: .horizontal)

      HStack(spacing: 8) {
        Text(model.targetLabel)
          .font(AppChromeStyle.labelFont(size: 11))
          .foregroundStyle(AppChromeStyle.primaryText)
          .lineLimit(1)

        Spacer(minLength: 0)

        IconActionButton(
          systemName: model.toggleSizeSymbolName,
          tooltip: model.drawerState == .compact ? "Expand Composer" : "Compact Composer"
        ) {
          _ = dispatch(.toggleSize)
        }
        .pointingHandCursor()

        IconActionButton(systemName: "trash", tooltip: "Clear Composer") {
          _ = dispatch(.clear)
        }
        .pointingHandCursor()

        IconActionButton(systemName: "xmark", tooltip: "Hide Composer") {
          _ = dispatch(.hide)
        }
        .pointingHandCursor()
      }
      .frame(height: 34)
      .padding(.horizontal, AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) {
        SeparatorLine(axis: .horizontal)
      }

      VStack(spacing: 8) {
        ComposerDraftTextEditor(
          workspaceTabID: model.workspaceTabID,
          text: draftBinding,
          isFocused: $inputFocused,
          pendingFocusRequest: $pendingFocusRequest,
          focusRequests: focusRequests,
          onFocusRequestCompleted: confirmFocusRequest,
          dispatchAction: dispatchAction,
          recordFocusTrace: recordFocusTrace
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            Text(model.targetDetail)
              .font(AppChromeStyle.labelFont(size: 11))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(1)

            if let inlineErrorText = model.inlineErrorText {
              Text(inlineErrorText)
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(.red)
                .lineLimit(2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          Button {
            _ = dispatch(.send)
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "paperplane.fill")
              Text("Send")
            }
            .frame(height: AppChromeStyle.controlHeight)
            .padding(.horizontal, 10)
          }
          .buttonStyle(.plain)
          .disabled(!model.canSend)
          .opacity(model.canSend ? 1 : 0.45)
          .pointingHandCursor()
        }
      }
      .padding(AppChromeStyle.innerPadding)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .overlay(alignment: .top) {
      SeparatorLine(axis: .horizontal)
    }
    .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: -8)
    .composerFocusRequest(
      workspaceTabID: model.workspaceTabID,
      isVisible: model.isVisible,
      nonce: model.focusRequestNonce,
      focusRequests: focusRequests,
      pendingFocusRequest: $pendingFocusRequest,
      recordFocusTrace: recordFocusTrace
    )
    .onDisappear {
      recordFocusTrace(
        composerFocusAttributes(
          phase: "drawer_disappear",
          workspaceTabID: model.workspaceTabID,
          nonce: model.focusRequestNonce,
          draftBody: model.draftBody,
          isFocused: inputFocused
        ),
        .succeeded
      )
      inputFocused = false
      pendingFocusRequest = nil
    }
  }

  func dispatch(_ control: Control) -> ActionDispatchResult {
    dispatchAction(actionRequest(for: control))
  }

  func actionRequest(for control: Control) -> ActionRequest {
    switch control {
    case .toggleSize:
      ActionRequest(id: model.toggleSizeActionID)
    case .clear:
      ActionRequest(id: "composer.clear")
    case .hide:
      ActionRequest(id: "composer.toggle")
    case .send:
      ActionRequest(id: "composer.send")
    }
  }

  func confirmFocusRequest(_ request: ComposerFocusRequestKey, didFocus: Bool) {
    if focusRequests.confirmFocus(
      workspaceTabID: request.workspaceTabID,
      nonce: request.nonce,
      didFocus: didFocus
    ) {
      recordFocusTrace(
        composerFocusAttributes(
          phase: "focus_request_confirmed",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: model.draftBody,
          didFocus: didFocus,
          isFocused: inputFocused
        ),
        .succeeded
      )
    }
    if didFocus, pendingFocusRequest == request {
      pendingFocusRequest = nil
    }
  }
}

extension View {
  func composerFocusRequest(
    workspaceTabID: WorkspaceTabID,
    isVisible: Bool,
    nonce: Int,
    focusRequests: ComposerFocusRequestTracker,
    pendingFocusRequest: Binding<ComposerFocusRequestKey?>,
    recordFocusTrace: @escaping ComposerFocusTraceRecorder = { _, _ in }
  ) -> some View {
    task(id: ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)) {
      let shouldRequestFocus = await MainActor.run {
        focusRequests.shouldRequestFocus(
          workspaceTabID: workspaceTabID,
          isVisible: isVisible,
          nonce: nonce
        )
      }
      guard
        shouldRequestFocus
      else {
        await MainActor.run {
          recordFocusTrace(
            composerFocusAttributes(
              phase: "focus_request_skipped",
              workspaceTabID: workspaceTabID,
              nonce: nonce,
              isVisible: isVisible
            ),
            .succeeded
          )
        }
        return
      }
      await MainActor.run {
        recordFocusTrace(
          composerFocusAttributes(
            phase: "focus_request_pending_set",
            workspaceTabID: workspaceTabID,
            nonce: nonce,
            isVisible: isVisible
          ),
          .succeeded
        )
        pendingFocusRequest.wrappedValue = ComposerFocusRequestKey(
          workspaceTabID: workspaceTabID,
          nonce: nonce
        )
      }
    }
  }
}

struct ComposerFocusRequestKey: Hashable {
  let workspaceTabID: WorkspaceTabID
  let nonce: Int
}

final class ComposerFocusRequestTracker {
  private var consumedRequests: Set<ComposerFocusRequestKey> = []

  init() {}

  func shouldRequestFocus(workspaceTabID: WorkspaceTabID, isVisible: Bool, nonce: Int) -> Bool {
    let request = ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)
    return isVisible && nonce > 0 && !consumedRequests.contains(request)
  }

  func confirmFocus(
    workspaceTabID: WorkspaceTabID,
    nonce: Int,
    didFocus: Bool
  ) -> Bool {
    guard didFocus else {
      return false
    }
    let request = ComposerFocusRequestKey(workspaceTabID: workspaceTabID, nonce: nonce)
    guard nonce > 0, !consumedRequests.contains(request) else {
      return false
    }
    consumedRequests.insert(request)
    return true
  }

  func contains(_ request: ComposerFocusRequestKey) -> Bool {
    consumedRequests.contains(request)
  }
}

struct ComposerDraftTextEditor: NSViewRepresentable {
  let workspaceTabID: WorkspaceTabID
  @Binding var text: String
  @Binding var isFocused: Bool
  @Binding var pendingFocusRequest: ComposerFocusRequestKey?
  let focusRequests: ComposerFocusRequestTracker
  let onFocusRequestCompleted: (ComposerFocusRequestKey, Bool) -> Void
  let dispatchAction: (ActionRequest) -> ActionDispatchResult
  let recordFocusTrace: ComposerFocusTraceRecorder

  func makeCoordinator() -> Coordinator {
    Coordinator(
      workspaceTabID: workspaceTabID,
      text: $text,
      isFocused: $isFocused,
      pendingFocusRequest: $pendingFocusRequest,
      focusRequests: focusRequests,
      onFocusRequestCompleted: onFocusRequestCompleted,
      dispatchAction: dispatchAction,
      recordFocusTrace: recordFocusTrace
    )
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.backgroundColor = .clear
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true

    let textView = ComposerDraftNSTextView()
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.containerSize = NSSize(
      width: scrollView.contentSize.width,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.textContainer?.widthTracksTextView = true
    textView.textContainerInset = NSSize(width: 8, height: 8)
    textView.drawsBackground = false
    textView.font = IbudoTheme.uiFont(size: 13)
    textView.textColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    textView.insertionPointColor = IbudoTheme.nsForeground
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.delegate = context.coordinator
    textView.string = text
    textView.placeholder = "Write anything here. Submit to paste to focused pane"
    textView.dispatchAction = dispatchAction
    textView.workspaceTabID = workspaceTabID
    textView.recordFocusTrace = recordFocusTrace
    textView.onWindowAttached = { [weak coordinator = context.coordinator, weak textView] in
      guard let coordinator, let textView else {
        return
      }
      coordinator.requestPendingFocus(from: textView)
    }
    context.coordinator.textView = textView
    scrollView.documentView = textView

    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? ComposerDraftNSTextView else {
      return
    }
    context.coordinator.text = $text
    context.coordinator.isFocused = $isFocused
    context.coordinator.pendingFocusRequest = $pendingFocusRequest
    context.coordinator.focusRequests = focusRequests
    context.coordinator.onFocusRequestCompleted = onFocusRequestCompleted
    context.coordinator.dispatchAction = dispatchAction
    context.coordinator.workspaceTabID = workspaceTabID
    context.coordinator.recordFocusTrace = recordFocusTrace
    textView.font = IbudoTheme.uiFont(size: 13)
    textView.textColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    textView.insertionPointColor = IbudoTheme.nsForeground
    textView.placeholder = "Write anything here. Submit to paste to focused pane"
    textView.dispatchAction = dispatchAction
    textView.workspaceTabID = workspaceTabID
    textView.recordFocusTrace = recordFocusTrace
    textView.onWindowAttached = { [weak coordinator = context.coordinator, weak textView] in
      guard let coordinator, let textView else {
        return
      }
      coordinator.requestPendingFocus(from: textView)
    }
    if textView.string != text {
      textView.string = text
      textView.needsDisplay = true
    }
    context.coordinator.requestPendingFocus(from: textView)
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var workspaceTabID: WorkspaceTabID
    var text: Binding<String>
    var isFocused: Binding<Bool>
    var pendingFocusRequest: Binding<ComposerFocusRequestKey?>
    var focusRequests: ComposerFocusRequestTracker
    var onFocusRequestCompleted: (ComposerFocusRequestKey, Bool) -> Void
    var dispatchAction: (ActionRequest) -> ActionDispatchResult
    var recordFocusTrace: ComposerFocusTraceRecorder
    var lastDraftWasEmpty: Bool?
    weak var textView: NSTextView?

    init(
      workspaceTabID: WorkspaceTabID,
      text: Binding<String>,
      isFocused: Binding<Bool>,
      pendingFocusRequest: Binding<ComposerFocusRequestKey?>,
      focusRequests: ComposerFocusRequestTracker,
      onFocusRequestCompleted: @escaping (ComposerFocusRequestKey, Bool) -> Void,
      dispatchAction: @escaping (ActionRequest) -> ActionDispatchResult,
      recordFocusTrace: @escaping ComposerFocusTraceRecorder
    ) {
      self.workspaceTabID = workspaceTabID
      self.text = text
      self.isFocused = isFocused
      self.pendingFocusRequest = pendingFocusRequest
      self.focusRequests = focusRequests
      self.onFocusRequestCompleted = onFocusRequestCompleted
      self.dispatchAction = dispatchAction
      self.recordFocusTrace = recordFocusTrace
      self.lastDraftWasEmpty = text.wrappedValue.isEmpty
    }

    @MainActor func requestPendingFocus(from textView: NSTextView) {
      guard let request = pendingFocusRequest.wrappedValue else {
        return
      }
      guard let window = textView.window else {
        return
      }
      if focusRequests.contains(request) {
        pendingFocusRequest.wrappedValue = nil
        recordFocusTrace(
          composerFocusAttributes(
            phase: "consumed_pending_focus_cleared",
            workspaceTabID: request.workspaceTabID,
            nonce: request.nonce,
            draftBody: textView.string,
            window: window,
            firstResponderAfter: window.firstResponder
          ),
          .succeeded
        )
        return
      }
      let before = window.firstResponder
      recordFocusTrace(
        composerFocusAttributes(
          phase: "pending_focus_attempt",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: textView.string,
          window: window,
          firstResponderBefore: before
        ),
        .succeeded
      )
      let didFocus = window.firstResponder === textView || window.makeFirstResponder(textView)
      recordFocusTrace(
        composerFocusAttributes(
          phase: "pending_focus_result",
          workspaceTabID: request.workspaceTabID,
          nonce: request.nonce,
          draftBody: textView.string,
          window: window,
          firstResponderBefore: before,
          firstResponderAfter: window.firstResponder,
          didFocus: didFocus
        ),
        didFocus ? .succeeded : .failed
      )
      if didFocus {
        pendingFocusRequest.wrappedValue = nil
        isFocused.wrappedValue = true
        onFocusRequestCompleted(request, true)
      }
    }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else {
        return
      }
      text.wrappedValue = textView.string
      textView.needsDisplay = true
      let draftIsEmpty = textView.string.isEmpty
      defer {
        lastDraftWasEmpty = draftIsEmpty
      }
      guard lastDraftWasEmpty != draftIsEmpty else {
        return
      }
      recordFocusTrace(
        composerFocusAttributes(
          phase: "draft_empty_state_changed",
          workspaceTabID: workspaceTabID,
          draftBody: textView.string,
          window: textView.window,
          firstResponderAfter: textView.window?.firstResponder,
          isFocused: isFocused.wrappedValue
        ),
        .succeeded
      )
    }

    func textDidBeginEditing(_ notification: Notification) {
      isFocused.wrappedValue = true
      recordFocusTrace(
        composerFocusAttributes(
          phase: "text_did_begin_editing",
          workspaceTabID: workspaceTabID,
          draftBody: (notification.object as? NSTextView)?.string,
          window: (notification.object as? NSTextView)?.window,
          firstResponderAfter: (notification.object as? NSTextView)?.window?.firstResponder,
          isFocused: true
        ),
        .succeeded
      )
    }

    func textDidEndEditing(_ notification: Notification) {
      isFocused.wrappedValue = false
      recordFocusTrace(
        composerFocusAttributes(
          phase: "text_did_end_editing",
          workspaceTabID: workspaceTabID,
          draftBody: (notification.object as? NSTextView)?.string,
          window: (notification.object as? NSTextView)?.window,
          firstResponderAfter: (notification.object as? NSTextView)?.window?.firstResponder,
          isFocused: false
        ),
        .succeeded
      )
    }
  }
}

final class ComposerDraftNSTextView: NSTextView, ComposerOwnedTextInputResponder {
  convenience init() {
    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    let textContainer = NSTextContainer(
      containerSize: NSSize(
        width: CGFloat.greatestFiniteMagnitude,
        height: CGFloat.greatestFiniteMagnitude
      )
    )
    textStorage.addLayoutManager(layoutManager)
    layoutManager.addTextContainer(textContainer)
    self.init(frame: .zero, textContainer: textContainer)
  }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    super.init(frame: frameRect, textContainer: container)
    disableAutomaticTextChanges()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    disableAutomaticTextChanges()
  }

  var placeholder = "" {
    didSet {
      needsDisplay = true
    }
  }

  var dispatchAction: (ActionRequest) -> ActionDispatchResult = { _ in
    .unavailable(
      ActionUnavailable(
        reason: "Action dispatch unavailable",
        diagnosticCode: "dispatch_unavailable"
      )
    )
  }
  var workspaceTabID: WorkspaceTabID?
  var recordFocusTrace: ComposerFocusTraceRecorder = { _, _ in }
  var onWindowAttached: (() -> Void)?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      recordTextViewFocusTrace(phase: "view_attached_to_window", status: .succeeded)
      onWindowAttached?()
    } else {
      recordTextViewFocusTrace(phase: "view_detached_from_window", status: .succeeded)
    }
  }

  override func becomeFirstResponder() -> Bool {
    let before = window?.firstResponder
    let result = super.becomeFirstResponder()
    recordTextViewFocusTrace(
      phase: "become_first_responder",
      firstResponderBefore: before,
      firstResponderAfter: window?.firstResponder,
      status: result ? .succeeded : .failed
    )
    return result
  }

  override func resignFirstResponder() -> Bool {
    let before = window?.firstResponder
    let result = super.resignFirstResponder()
    recordTextViewFocusTrace(
      phase: "resign_first_responder",
      firstResponderBefore: before,
      firstResponderAfter: window?.firstResponder,
      status: result ? .succeeded : .failed
    )
    return result
  }

  override func keyDown(with event: NSEvent) {
    switch ComposerDraftTextKeyRouter.action(
      keyCode: event.keyCode,
      modifierFlags: event.modifierFlags,
      hasMarkedText: hasMarkedText()
    ) {
    case .send:
      _ = dispatchAction(ActionRequest(id: "composer.send"))
    case .insertNewline:
      insertText("\n", replacementRange: selectedRange())
    case .native:
      super.keyDown(with: event)
    }
  }

  private func recordTextViewFocusTrace(
    phase: String,
    firstResponderBefore: NSResponder? = nil,
    firstResponderAfter: NSResponder? = nil,
    status: RuntimeTraceStatus
  ) {
    guard let workspaceTabID else {
      return
    }
    recordFocusTrace(
      composerFocusAttributes(
        phase: phase,
        workspaceTabID: workspaceTabID,
        draftBody: string,
        window: window,
        firstResponderBefore: firstResponderBefore,
        firstResponderAfter: firstResponderAfter,
        didFocus: window?.firstResponder === self,
        isFocused: window?.firstResponder === self
      ),
      status
    )
  }

  private func disableAutomaticTextChanges() {
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticTextCompletionEnabled = false
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)

    guard string.isEmpty, !placeholder.isEmpty else {
      return
    }

    let origin = NSPoint(
      x: textContainerInset.width + 5,
      y: textContainerInset.height
    )
    placeholder.draw(
      at: origin,
      withAttributes: [
        .font: font ?? IbudoTheme.uiFont(size: 13),
        .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.40),
      ]
    )
  }
}

@MainActor func composerFocusAttributes(
  phase: String,
  workspaceTabID: WorkspaceTabID,
  nonce: Int? = nil,
  draftBody: String? = nil,
  window: NSWindow? = nil,
  firstResponderBefore: NSResponder? = nil,
  firstResponderAfter: NSResponder? = nil,
  didFocus: Bool? = nil,
  isFocused: Bool? = nil,
  isVisible: Bool? = nil
) -> [String: RuntimeTraceAttributeValue] {
  var attributes: [String: RuntimeTraceAttributeValue] = [
    "focus.phase": .string(phase),
    "focus.owner.requested": .string("composer"),
    "composer.workspace_tab.id": .string(workspaceTabID.rawValue),
    "window.id": window.map { .string(String($0.windowNumber)) } ?? .null,
  ]
  attributes["composer.focus_request.nonce"] = nonce.map { .number(Double($0)) } ?? .null
  attributes["composer.draft.length"] = draftBody.map { .number(Double($0.count)) } ?? .null
  attributes["composer.draft.is_empty"] = draftBody.map { .bool($0.isEmpty) } ?? .null
  attributes["composer.did_focus"] = didFocus.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["composer.is_focused_binding"] =
    isFocused.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["composer.is_visible"] = isVisible.map(RuntimeTraceAttributeValue.bool) ?? .null
  attributes["appkit.first_responder.before.class"] =
    firstResponderBefore.map { .string(String(describing: type(of: $0))) } ?? .null
  attributes["appkit.first_responder.after.class"] =
    firstResponderAfter.map { .string(String(describing: type(of: $0))) } ?? .null
  return attributes
}

enum ComposerDraftTextKeyAction: Equatable {
  case send
  case insertNewline
  case native
}

enum ComposerDraftTextKeyRouter {
  static func action(
    keyCode: UInt16,
    modifierFlags: NSEvent.ModifierFlags,
    hasMarkedText: Bool
  ) -> ComposerDraftTextKeyAction {
    guard keyCode == 36 else {
      return .native
    }

    let modifiers =
      modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)
    if modifiers.isEmpty {
      return hasMarkedText ? .native : .send
    }

    if !modifiers.isDisjoint(with: [.shift, .option])
      && modifiers.subtracting([.shift, .option]).isEmpty
    {
      return .insertNewline
    }

    return .native
  }
}

struct StatusBarView: View {
  let modes: [RightSidebarModeDescriptor]
  let activeMode: RightSidebarModeDescriptor?
  let selectMode: (RightSidebarModeDescriptor) -> Void

  var body: some View {
    HStack(spacing: 10) {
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
        .accessibilityLabel(mode.label)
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
