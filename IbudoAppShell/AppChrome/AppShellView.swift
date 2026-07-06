import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerState = ComposerEmptyState.noTerminalTarget
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let rightSidebarState: () -> RightSidebarPresentationState
  private let snippets: () -> [Snippet]
  private let snippetsLoadState: () -> SnippetsPanelLoadState
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let dispatchSnippetAction:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  private let dispatchSSHAction: (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  private let focusTraceRecorder: FocusTransitionTraceRecorder?
  private let snippetEditIntentState: SnippetsPanelEditIntentState?
  private let sshPickerIntentState: SSHPickerIntentState?
  private let refreshSnippets: () -> Void
  private let onSidebarPresentationChanged: () -> Void
  private let workspaceTabLeadingInset: CGFloat
  private let showsWorkspaceTabStrip: Bool
  private let rightSidebarMaximumWidthBudget: CGFloat?
  @State private var inspectorPresented = false
  @State private var composerPresented = false
  @State private var activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  @State private var snippetsPanelState = SnippetsPanelState()
  @State private var sshPickerState = SSHPickerState()
  @State private var isSSHPickerPresented = false
  @State private var sidebarPresentationRevision = 0
  @State private var rightSidebarWasPresented = false
  @State private var rightSidebarOpenedContext: ActionContextSnapshot?
  private let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.currentActionContext = { ActionContextSnapshot() }
    self.currentBonsplitSurface = { nil }
    self.workspaceTabStripModel = { .placeholder }
    self.rightSidebarState = { RightSidebarPresentationState() }
    self.snippets = { [] }
    self.snippetsLoadState = { .idle }
    self.dispatchWorkspaceTabAction = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.dispatchSnippetAction = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.dispatchSSHAction = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.focusTraceRecorder = nil
    self.snippetEditIntentState = nil
    self.sshPickerIntentState = nil
    self.refreshSnippets = {}
    self.onSidebarPresentationChanged = {}
    self.workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
    self.showsWorkspaceTabStrip = true
    self.rightSidebarMaximumWidthBudget = nil
    self.commandPaletteController = commandPaletteController
  }

  init(
    currentActionContext: @escaping () -> ActionContextSnapshot,
    currentBonsplitSurface: @escaping () -> BonsplitWorkspaceTabSurface? = { nil },
    workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
    rightSidebarState: @escaping () -> RightSidebarPresentationState = {
      RightSidebarPresentationState()
    },
    snippets: @escaping () -> [Snippet] = { [] },
    snippetsLoadState: @escaping () -> SnippetsPanelLoadState = { .idle },
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    dispatchSnippetAction:
      @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      },
    dispatchSSHAction: @escaping (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult = {
      _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    focusTraceRecorder: FocusTransitionTraceRecorder? = nil,
    snippetEditIntentState: SnippetsPanelEditIntentState? = nil,
    sshPickerIntentState: SSHPickerIntentState? = nil,
    refreshSnippets: @escaping () -> Void = {},
    onSidebarPresentationChanged: @escaping () -> Void = {},
    snippetsPanelState: SnippetsPanelState = SnippetsPanelState(),
    workspaceTabLeadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth,
    showsWorkspaceTabStrip: Bool = true,
    rightSidebarMaximumWidthBudget: CGFloat? = nil,
    commandPaletteController: CommandPaletteController? = nil
  ) {
    self.currentActionContext = currentActionContext
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceTabStripModel = workspaceTabStripModel
    self.rightSidebarState = rightSidebarState
    self.snippets = snippets
    self.snippetsLoadState = snippetsLoadState
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.dispatchSnippetAction = dispatchSnippetAction
    self.dispatchSSHAction = dispatchSSHAction
    self.focusTraceRecorder = focusTraceRecorder
    self.snippetEditIntentState = snippetEditIntentState
    self.sshPickerIntentState = sshPickerIntentState
    self.refreshSnippets = refreshSnippets
    self.onSidebarPresentationChanged = onSidebarPresentationChanged
    _snippetsPanelState = State(initialValue: snippetsPanelState)
    self.workspaceTabLeadingInset = workspaceTabLeadingInset
    self.showsWorkspaceTabStrip = showsWorkspaceTabStrip
    self.rightSidebarMaximumWidthBudget = rightSidebarMaximumWidthBudget
    self.commandPaletteController = commandPaletteController
  }

  var body: some View {
    ZStack(alignment: .top) {
      shell

      if let commandPaletteController {
        CommandPaletteOverlay(controller: commandPaletteController)
      }
    }
    .sheet(isPresented: snippetsEditorPresented) {
      snippetsEditorSheet
    }
    .sheet(isPresented: $isSSHPickerPresented) {
      SSHPickerView(
        state: $sshPickerState,
        submit: submitSSHPicker,
        cancel: closeSSHPicker
      )
    }
    .confirmationDialog(
      snippetsDeleteConfirmationPrompt?.title ?? "",
      isPresented: snippetsDeleteConfirmationPresented,
      titleVisibility: .visible,
      presenting: snippetsDeleteConfirmationPrompt
    ) { _ in
      Button("Delete", role: .destructive) {
        snippetsPanelState.confirmDelete(
          dispatch: dispatchSnippetActionFromPanel,
          refresh: refreshSnippets
        )
      }
      Button("Cancel", role: .cancel) {
        snippetsPanelState.pendingDeleteConfirmation = nil
      }
    } message: { prompt in
      Text(prompt.message)
    }
  }

  private var shell: some View {
    Group {
      if isRightSidebarPresented {
        AppShellRightSidebarSplitView(
          minimumSidebarWidth: activeModeMinimumWidth,
          idealSidebarWidth: activeModeSidebarIdealWidth,
          maximumSidebarWidth: activeModeMaximumWidth
        ) {
          leadingShellContent
        } sidebar: {
          rightSidebarColumn
        }
      } else {
        leadingShellContent
      }
    }
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      AppShellRouteContextProvider.currentActionContext = shellActionContext
      syncRightSidebarPresentationForSelectedTab()
    }
    .onChange(of: snippetsPanelState.selectedSnippetID) { _, _ in
      AppShellRouteContextProvider.currentActionContext = shellActionContext
    }
    .onChange(of: workspaceTabStripModel().selectedTabID) { _, _ in
      syncRightSidebarPresentationForSelectedTab()
    }
    .onChange(of: rightSidebarState()) { _, _ in
      recordRightSidebarPresentation(isRightSidebarPresented)
    }
    .onChange(of: snippetEditIntentState?.editor) { _, editor in
      guard let editor else {
        return
      }
      snippetsPanelState.openEditor(editor)
      snippetEditIntentState?.clear()
    }
    .onChange(of: sshPickerIntentState?.isPresented) { _, isPresented in
      guard isPresented == true else {
        return
      }
      sshPickerState = SSHPickerState()
      sshPickerIntentState?.clear()
      isSSHPickerPresented = true
    }
  }

  private var leadingShellContent: some View {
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

      StatusBarView(
        modes: sidebarModes,
        activeMode: presentedSidebarMode,
        selectMode: selectSidebarMode
      )
      .frame(height: AppChromeStyle.statusBarHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var rightSidebarColumn: some View {
    RightSidebarView(
      modes: sidebarModes,
      activeMode: presentedSidebarMode,
      sidebarPresentation: rightSidebarState(),
      snippetsModel: SnippetsPanelModel(snippets: snippets(), loadState: snippetsLoadState()),
      snippetsState: $snippetsPanelState,
      dispatchSnippetAction: dispatchSnippetActionFromPanel,
      refreshSnippets: refreshSnippets
    )
    .frame(maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
    .overlay(alignment: .leading) {
      SeparatorLine(axis: .vertical)
    }
  }

  private var snippetsEditorPresented: Binding<Bool> {
    Binding {
      snippetsPanelState.editor != nil
    } set: { isPresented in
      if !isPresented {
        snippetsPanelState.cancelEditor()
      }
    }
  }

  private var snippetsDeleteConfirmationPresented: Binding<Bool> {
    Binding {
      snippetsPanelState.pendingDeleteConfirmation != nil
    } set: { isPresented in
      if !isPresented {
        snippetsPanelState.pendingDeleteConfirmation = nil
      }
    }
  }

  private var snippetsDeleteConfirmationPrompt: ActionConfirmationPrompt? {
    snippetsPanelState.pendingDeleteConfirmation?.prompt
  }

  private func submitSSHPicker() {
    sshPickerState.submit(
      dispatch: { request in dispatchSSHAction(request, currentActionContext()) },
      close: closeSSHPicker
    )
  }

  private func closeSSHPicker() {
    sshPickerIntentState?.clear()
    isSSHPickerPresented = false
  }

  @ViewBuilder
  private var snippetsEditorSheet: some View {
    if let editor = snippetsPanelState.editor {
      SnippetsPanelEditorView(
        editor: editor,
        failureMessage: snippetsPanelState.failureMessage,
        updateDraft: { snippetsPanelState.updateDraft(title: $0, body: $1) },
        save: {
          snippetsPanelState.save(
            model: SnippetsPanelModel(snippets: snippets(), loadState: snippetsLoadState()),
            dispatch: dispatchSnippetActionFromPanel,
            refresh: refreshSnippets
          )
        },
        cancel: { snippetsPanelState.cancelEditor() }
      )
      .id(editor.identity)
    }
  }

  private var isRightSidebarPresented: Bool {
    _ = sidebarPresentationRevision
    return rightSidebarState().isInspectorPresented(
      localInspectorPresented: inspectorPresented,
      localMode: activeSidebarMode.id
    )
  }

  private var presentedSidebarMode: RightSidebarModeDescriptor {
    _ = sidebarPresentationRevision
    if let presentedModeID = rightSidebarState().presentedMode(
      localMode: activeSidebarMode.id,
      localInspectorPresented: inspectorPresented
    ),
      let mode = sidebarModes.first(where: { $0.id == presentedModeID })
    {
      return mode
    }
    return activeSidebarMode
  }

  private var activeModeSidebarIdealWidth: CGFloat {
    max(activeModeMinimumWidth, min(activeModeDefaultWidth, activeModeMaximumWidth))
  }

  private func selectSidebarMode(_ mode: RightSidebarModeDescriptor) {
    if mode.id == .snippets {
      let transition = rightSidebarState().snippetsSelectionTransition(
        localMode: activeSidebarMode.id,
        localInspectorPresented: inspectorPresented
      )
      if transition.dispatchesRuntimeToggle {
        SnippetsSidebarEntrypoint().toggle(dispatch: dispatchWorkspaceTabAction)
      }
      activeSidebarMode = sidebarModes.first(where: { $0.id == transition.localMode }) ?? mode
      inspectorPresented = transition.localInspectorPresented
      sidebarPresentationRevision += 1
      recordRightSidebarPresentation(isRightSidebarPresented)
      return
    }

    activeSidebarMode = mode
    inspectorPresented = true
    sidebarPresentationRevision += 1
    recordRightSidebarPresentation(isRightSidebarPresented)
  }

  private func syncRightSidebarPresentationForSelectedTab() {
    let isPresented = isRightSidebarPresented
    rightSidebarWasPresented = isPresented
    rightSidebarOpenedContext = isPresented ? currentActionContext() : nil
  }

  private func recordRightSidebarPresentation(_ isPresented: Bool) {
    if isPresented && !rightSidebarWasPresented {
      rightSidebarOpenedContext = currentActionContext()
    } else if !isPresented && rightSidebarWasPresented {
      let openedContext = rightSidebarOpenedContext
      let currentContext = currentActionContext()
      rightSidebarOpenedContext = nil
      if let openedContext,
        let openedTabID = openedContext.workspaceTab?.id,
        let currentTabID = currentContext.workspaceTab?.id,
        openedTabID == currentTabID
      {
        restorePaneFocusAfterSidebarClose(openedContext)
      }
    }

    rightSidebarWasPresented = isPresented
    onSidebarPresentationChanged()
  }

  private func restorePaneFocusAfterSidebarClose(_ openedContext: ActionContextSnapshot) {
    guard
      let openedTabID = openedContext.workspaceTab?.id,
      let openedFocusedPane = openedContext.focusedPane,
      openedFocusedPane.kind.isTerminalLike
    else {
      return
    }

    focusTraceRecorder?.recordRestoreRequested(
      attributes: focusDiagnosticAttributes(
        reason: "right_sidebar_closed",
        context: openedContext,
        currentOwner: .string("right_sidebar"),
        capturedOwner: focusOwnerAttribute(for: openedContext),
        restoredOwner: focusOwnerAttribute(for: openedContext)
      )
    )
    _ = dispatchWorkspaceTabAction(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(openedTabID.rawValue),
          "pane_id": .string(openedFocusedPane.id.rawValue),
        ]
      )
    )
  }

  private func focusDiagnosticAttributes(
    reason: String,
    context: ActionContextSnapshot,
    currentOwner: RuntimeTraceAttributeValue,
    capturedOwner: RuntimeTraceAttributeValue,
    restoredOwner: RuntimeTraceAttributeValue
  ) -> [String: RuntimeTraceAttributeValue] {
    [
      "focus.reason": .string(reason),
      "focus.owner.current": currentOwner,
      "focus.owner.captured": capturedOwner,
      "focus.owner.restored": restoredOwner,
      "window.id": stringOrNull(context.focusedWindowID),
      "appkit.first_responder.class": .null,
      "appkit.first_responder.is_text_input": .null,
      "appkit.first_responder.has_marked_text": .null,
      "pane.focused.id": stringOrNull(context.focusedPane?.id.rawValue),
      "pane.focused.kind": stringOrNull(context.focusedPane?.kind.rawValue),
      "pane.last_terminal_like.id": stringOrNull(context.lastTerminalLikePane?.id.rawValue),
      "terminal_runtime.focused_pane.id": .null,
      "route.command_palette_open": .null,
      "route.composer_focused": .null,
      "route.native_text_input_focused": .null,
      "route.terminal_focused": .null,
      "route.modal_active": context.modalState == nil ? .bool(false) : .bool(true),
      "diagnostic.code": .null,
    ]
  }

  private func focusOwnerAttribute(for context: ActionContextSnapshot) -> RuntimeTraceAttributeValue {
    if context.focusedPane?.kind.isTerminalLike == true {
      return .string("terminal")
    }
    if context.focusedPane != nil {
      return .string("pane")
    }
    if context.modalState != nil {
      return .string("modal")
    }
    return .null
  }

  private func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }

  private func shellActionContext() -> ActionContextSnapshot {
    snippetsPanelState.applyingSelection(to: currentActionContext())
  }

  private func dispatchSnippetActionFromPanel(
    _ request: ActionRequest,
    _ confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    snippetsPanelState.dispatchingSelection(
      request,
      confirmation: confirmation,
      baseContext: currentActionContext(),
      dispatch: dispatchSnippetAction
    )
  }

  private var activeModeMinimumWidth: CGFloat {
    AppChromeStyle.rightSidebarMinimumWidth
  }

  private var activeModeDefaultWidth: CGFloat {
    AppChromeStyle.rightSidebarIdealWidth
  }

  private var activeModeMaximumWidth: CGFloat {
    AppChromeStyle.rightSidebarMaximumWidth(
      maximumBudget: rightSidebarMaximumWidthBudget
    )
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
