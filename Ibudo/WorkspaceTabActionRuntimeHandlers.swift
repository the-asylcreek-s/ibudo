import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

typealias WorkspaceTabStoreForActionContextProvider =
  @MainActor @Sendable (ActionContextSnapshot) -> WorkspaceTabStore?
typealias WorkspaceTabPaneFocusHandler =
  @MainActor @Sendable (WorkspaceTabID, PaneContentID, ActionContextSnapshot) ->
  ActionDispatchResult
typealias WorkspaceTabFilesSidebarShownHandler =
  @MainActor @Sendable (WorkspaceTabID, ActionContextSnapshot) -> Void
typealias WorkspaceTabSidebarChangedHandler =
  @MainActor @Sendable (WorkspaceTabID, ActionContextSnapshot) -> Void

@MainActor
extension WorkspaceTabActionHandlers {
  private typealias TabStoreForContext = @MainActor (ActionContextSnapshot) -> WorkspaceTabStore

  static func storeBacked(
    _ store: WorkspaceTabStore,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    closer: PaneCloser? = nil,
    creator: SessionCreator? = nil,
    reorderReporter: WorkspaceTabReorderReporter? = nil,
    titleOrderSender: @escaping @MainActor () -> TitleOrderSender? = { nil },
    askForTitle: @escaping @MainActor (String) -> String? = {
      AppShellTitleRenamePrompt.title(for: "Tab", currentTitle: $0)
    }
  ) -> WorkspaceTabActionHandlers {
    storeBacked(
      storeProvider: { store },
      focusPaneKeyboardOwner: nil,
      onFilesSidebarShown: onFilesSidebarShown,
      onSidebarChanged: onSidebarChanged,
      closer: closer,
      creator: creator,
      reorderReporter: reorderReporter,
      titleOrderSender: titleOrderSender,
      askForTitle: askForTitle
    )
  }

  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler? = nil,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    closer: PaneCloser? = nil,
    creator: SessionCreator? = nil,
    reorderReporter: WorkspaceTabReorderReporter? = nil,
    titleOrderSender: @escaping @MainActor () -> TitleOrderSender? = { nil },
    askForTitle: @escaping @MainActor (String) -> String? = {
      AppShellTitleRenamePrompt.title(for: "Tab", currentTitle: $0)
    }
  ) -> WorkspaceTabActionHandlers {
    let store: TabStoreForContext = {
      resolvedStore(storeProvider, storeProviderForContext: storeProviderForContext, context: $0)
    }
    let rename = TitleOrderCommand.handlers(prepare: renamePreparation(store), sender: titleOrderSender)
    let clearTitle = TitleOrderCommand.handlers(
      prepare: clearTitlePreparation(store), sender: titleOrderSender)
    let move = TitleOrderCommand.handlers(
      prepare: movePreparation(store, reporter: reorderReporter), sender: titleOrderSender)
    let reorder = TitleOrderCommand.handlers(
      prepare: reorderPreparation(store, reporter: reorderReporter), sender: titleOrderSender)
    return WorkspaceTabActionHandlers(
      create: createHandler(
        storeProvider, storeProviderForContext: storeProviderForContext, creator: creator,
        focusPaneKeyboardOwner: focusPaneKeyboardOwner),
      select: selectHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        focusPaneKeyboardOwner: focusPaneKeyboardOwner
      ),
      rename: rename.sync,
      close: closeHandler(),
      createAsync: createAsyncHandler(
        storeProvider, storeProviderForContext: storeProviderForContext, creator: creator,
        focusPaneKeyboardOwner: focusPaneKeyboardOwner),
      renameAsync: rename.async,
      openRenameModal: openRenameModalHandler(store, rename: rename.sync, askForTitle: askForTitle),
      clearTitle: clearTitle.sync,
      clearTitleAsync: clearTitle.async,
      closeAvailability: closeAvailability(store),
      closeAsync: closeAsyncHandler(store, closer: closer),
      reorderAvailability: reorderAvailability(
        storeProvider, storeProviderForContext: storeProviderForContext),
      reorder: reorder.sync,
      reorderAsync: reorder.async,
      moveAvailability: moveAvailability(store),
      move: move.sync,
      moveAsync: move.async,
      toggleSnippetsSidebarAvailability: { _, _ in .available },
      toggleSnippetsSidebar: toggleSnippetsSidebarHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        onSidebarChanged: onSidebarChanged
      ),
      toggleFilesSidebarAvailability: { _, _ in .available },
      toggleFilesSidebar: toggleFilesSidebarHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        onFilesSidebarShown: onFilesSidebarShown,
        onSidebarChanged: onSidebarChanged
      ),
      toggleGitSidebarAvailability: { _, _ in .available },
      toggleGitSidebar: toggleGitSidebarHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        onSidebarChanged: onSidebarChanged
      ),
      activitySidebarAvailability: { _, _ in .available },
      toggleActivitySidebar: activitySidebarHandler(
        storeProvider, storeProviderForContext: storeProviderForContext,
        show: false, onSidebarChanged: onSidebarChanged
      ),
      showActivitySidebar: activitySidebarHandler(
        storeProvider, storeProviderForContext: storeProviderForContext,
        show: true, onSidebarChanged: onSidebarChanged
      ),
      toggleSSHSidebarAvailability: { _, _ in .available },
      toggleSSHSidebar: toggleSSHSidebarHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        onSidebarChanged: onSidebarChanged
      ),
      togglePortsSidebarAvailability: { _, _ in .available },
      togglePortsSidebar: togglePortsSidebarHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        onSidebarChanged: onSidebarChanged
      )
    )
  }

  /// What a new tab needs from the action's workspace: the pane the server copies the folder from,
  /// the workspace the user clicked in, and how to show the tab once it arrives.
  private struct TabCreation {
    let source: PaneContentID
    let workspaceID: WorkspaceID
    let select: SessionCreator.Select
  }

  private static func tabCreation(
    _ store: WorkspaceTabStore, creator: SessionCreator, context: ActionContextSnapshot,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) -> TabCreation? {
    guard let workspaces = creator.store(),
      let workspace = workspaces.workspaces.first(where: { $0.tabStore === store }),
      let tab = store.selectedTab,
      let source = tab.focusState.lastFocusedTerminalLikePaneContentID ?? tab.paneContents.first?.id
    else { return nil }
    return TabCreation(
      source: source, workspaceID: workspace.id,
      select: { created in
        guard case .selected = store.selectTab(created.tabID) else { return }
        focusSelectedPane(
          in: created.tabID, store: store, context: context,
          focusPaneKeyboardOwner: focusPaneKeyboardOwner)
      })
  }

  private static func creationUnavailable() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "The tab could not be created.", diagnosticCode: "tab_source_unavailable"))
  }

  private static func createHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    creator: SessionCreator?,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) -> ActionHandler {
    { _, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.create")
      }
      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider, storeProviderForContext: storeProviderForContext, context: context)
        guard let creator,
          let creation = tabCreation(
            store, creator: creator, context: context,
            focusPaneKeyboardOwner: focusPaneKeyboardOwner)
        else { return creationUnavailable() }
        return creator.startCreateTab(
          from: creation.source, in: creation.workspaceID, actionID: "workspace_tab.create",
          select: creation.select)
      }
    }
  }

  private static func createAsyncHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    creator: SessionCreator?,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      let store = resolvedStore(
        storeProvider, storeProviderForContext: storeProviderForContext, context: context)
      guard let creator,
        let creation = tabCreation(
          store, creator: creator, context: context,
          focusPaneKeyboardOwner: focusPaneKeyboardOwner)
      else { return creationUnavailable() }
      return await creator.createTab(
        from: creation.source, in: creation.workspaceID,
        program: payloadString("program", in: request), actionID: request.id,
        select: creation.select)
    }
  }

  private static func selectHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.select")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.select",
          message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id"
        )
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = WorkspaceTabID(id)
        switch store.selectTab(tabID) {
        case .selected:
          focusSelectedPane(
            in: tabID,
            store: store,
            context: context,
            focusPaneKeyboardOwner: focusPaneKeyboardOwner
          )
          return succeeded("workspace_tab.select")
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private static func focusSelectedPane(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    context: ActionContextSnapshot,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) {
    guard
      let focusPaneKeyboardOwner,
      let tab = store.tabs.first(where: { $0.id == tabID }),
      let paneID = tab.focusState.selectedPaneContentID
    else {
      return
    }

    _ = focusPaneKeyboardOwner(tabID, paneID, context)
  }

  private static func renamePreparation(_ store: @escaping TabStoreForContext) -> TitleOrderPrepare {
    { request, context in
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return .refused(
          missingPayloadFailure(
            actionID: request.id, message: "Missing workspace tab ID.",
            diagnosticCode: "missing_workspace_tab_id"))
      }
      guard let title = payloadString("title", in: request) else {
        return .refused(
          missingPayloadFailure(
            actionID: request.id, message: "Missing workspace tab title.",
            diagnosticCode: "missing_workspace_tab_title"))
      }
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .refused(
          .unavailable(
            ActionUnavailable(
              reason: "Workspace tab title cannot be empty.",
              diagnosticCode: "invalid_workspace_tab_title")))
      }
      let tabID = WorkspaceTabID(id)
      guard store(context).tabs.contains(where: { $0.id == tabID }) else {
        return .refused(workspaceTabNotFound())
      }
      return .send(.renameTab(tabID, title: title))
    }
  }

  private static func clearTitlePreparation(_ store: @escaping TabStoreForContext) -> TitleOrderPrepare {
    { request, context in
      let tabID = targetTabID(request, context: context, in: store(context))
      guard store(context).tabs.contains(where: { $0.id == tabID }) else {
        return .refused(workspaceTabNotFound())
      }
      return .send(.clearTabTitle(tabID))
    }
  }

  private static func reorderAvailability(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider, storeProviderForContext: storeProviderForContext, context: context)
        if let id = payloadString("before_workspace_tab_id", in: request),
          !store.tabs.contains(where: { $0.id.rawValue == id })
        {
          return .unavailable(
            ActionUnavailable(
              reason: "Destination tab is not in the addressed workspace.",
              diagnosticCode: "workspace_tab_not_found"
            ))
        }
        return .available
      }
    }
  }

  private static func reorderPreparation(
    _ store: @escaping TabStoreForContext, reporter: WorkspaceTabReorderReporter?
  ) -> TitleOrderPrepare {
    { request, context in
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return .refused(
          missingPayloadFailure(
            actionID: request.id,
            message: "Missing workspace tab ID.", diagnosticCode: "missing_workspace_tab_id"))
      }
      let tabs = store(context).tabs.map(\.id)
      let tabID = WorkspaceTabID(id)
      let destination = payloadString("before_workspace_tab_id", in: request).map {
        WorkspaceTabID($0)
      }
      guard let oldIndex = tabs.firstIndex(of: tabID), destination.map(tabs.contains) ?? true else {
        return .refused(workspaceTabNotFound())
      }
      var moved = tabs
      moved.remove(at: oldIndex)
      moved.insert(tabID, at: destination.flatMap(moved.firstIndex(of:)) ?? moved.count)
      let record = { (changed: Bool) in
        reporter?.record(
          tabID: tabID, beforeTabID: destination, workspaceID: context.workspace?.id,
          oldPosition: oldIndex + 1,
          newPosition: (changed ? moved.firstIndex(of: tabID) ?? oldIndex : oldIndex) + 1,
          changed: changed)
      }
      guard destination != tabID, moved != tabs else {
        record(false)
        return .done(succeeded(request.id))
      }
      return .send(.reorderTab(tabID, before: destination), sent: { record(true) })
    }
  }

  /// The tab the request names, or else the current one.
  private static func targetTabID(
    _ request: ActionRequest, context: ActionContextSnapshot, in store: WorkspaceTabStore
  ) -> WorkspaceTabID {
    payloadString("workspace_tab_id", in: request).map { WorkspaceTabID($0) }
      ?? context.workspaceTab?.id ?? store.selectedTabID
  }

  /// Asks for the title after the dispatch is over, so the palette has closed by then.
  private static func openRenameModalHandler(
    _ store: @escaping TabStoreForContext, rename: @escaping ActionHandler,
    askForTitle: @escaping @MainActor (String) -> String?
  ) -> ActionHandler {
    { request, context, _ in
      MainActor.assumeIsolated {
        let store = store(context)
        let tabID = targetTabID(request, context: context, in: store)
        guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
          return workspaceTabNotFound()
        }
        whenRunLoopIsIdle {
          guard let title = askForTitle(tab.actionContextTitle) else { return }
          let renaming = ActionRequest(
            id: "workspace_tab.rename",
            payload: ["workspace_tab_id": .string(tabID.rawValue), "title": .string(title)])
          GestureFailurePresenter.report(rename(renaming, context, .none))
        }
        return succeeded(request.id)
      }
    }
  }

  private static func moveAvailability(
    _ store: @escaping TabStoreForContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let store = store(context)
        let last = movesLeft(request) ? store.visibleTabs.first : store.visibleTabs.last
        guard targetTabID(request, context: context, in: store) == last?.id else {
          return .available
        }
        return .unavailable(
          ActionUnavailable(
            reason: "The tab is already at the end of the tab bar.",
            diagnosticCode: "workspace_tab_at_edge"))
      }
    }
  }

  private static func movePreparation(
    _ store: @escaping TabStoreForContext, reporter: WorkspaceTabReorderReporter?
  ) -> TitleOrderPrepare {
    let reorder = reorderPreparation(store, reporter: reporter)
    return { request, context in
      let tabs = store(context).visibleTabs.map(\.id)
      let tabID = targetTabID(request, context: context, in: store(context))
      guard let index = tabs.firstIndex(of: tabID) else { return .refused(workspaceTabNotFound()) }
      let destination = movesLeft(request) ? max(0, index - 1) : index + 2
      var payload = ["workspace_tab_id": ActionPayload.string(tabID.rawValue)]
      if tabs.indices.contains(destination) {
        payload["before_workspace_tab_id"] = .string(tabs[destination].rawValue)
      }
      return reorder(ActionRequest(id: request.id, payload: payload), context)
    }
  }

  private nonisolated static func movesLeft(_ request: ActionRequest) -> Bool {
    request.id == "workspace_tab.move_left"
  }

  /// The server refuses to close the last tab. Said here too, so the palette does not offer it.
  private static func closeAvailability(
    _ store: @escaping TabStoreForContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        // A named tab can be in another workspace.
        guard request.payload["workspace_tab_id"] == nil, store(context).tabs.count < 2 else {
          return .available
        }
        return .unavailable(
          ActionUnavailable(
            reason: "Cannot close the last workspace tab.", diagnosticCode: "last_workspace_tab"))
      }
    }
  }

  /// A close is a server command and so always dispatched async; the dispatch sites pick the
  /// async path from the descriptor.
  private static func closeHandler() -> ActionHandler {
    { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Close needs the async dispatch.", diagnosticCode: "close_requires_async"))
    }
  }

  private static func closeAsyncHandler(
    _ store: @escaping TabStoreForContext, closer: PaneCloser?
  ) -> AsyncActionHandler {
    { request, context, confirmation, _ in
      guard let closer else {
        return .unavailable(
          ActionUnavailable(
            reason: "Close is unavailable.", diagnosticCode: "close_unavailable"))
      }
      return await closer.closeTab(
        targetTabID(request, context: context, in: store(context)), confirmation: confirmation)
    }
  }

  private static func toggleSnippetsSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        store.toggleSidebarMode(.snippets, for: tabID)
        if store.tabs.first(where: { $0.id == tabID })?.sidebarState != previousSidebarState {
          onSidebarChanged?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func toggleFilesSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler?,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        store.toggleSidebarMode(.files, for: tabID)
        let currentSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        if previousSidebarState != currentSidebarState {
          onSidebarChanged?(tabID, context)
        }
        if currentSidebarState?.activeMode == .files,
          currentSidebarState?.isVisible == true,
          previousSidebarState != currentSidebarState
        {
          onFilesSidebarShown?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func toggleGitSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        store.toggleSidebarMode(.git, for: tabID)
        if store.tabs.first(where: { $0.id == tabID })?.sidebarState != previousSidebarState {
          onSidebarChanged?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func activitySidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    show: Bool,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }
      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider, storeProviderForContext: storeProviderForContext, context: context)
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        if show {
          store.showSidebarMode(.activity, for: tabID)
        } else {
          store.toggleSidebarMode(.activity, for: tabID)
        }
        if store.tabs.first(where: { $0.id == tabID })?.sidebarState != previousSidebarState {
          onSidebarChanged?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func toggleSSHSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        store.toggleSidebarMode(.ssh, for: tabID)
        if store.tabs.first(where: { $0.id == tabID })?.sidebarState != previousSidebarState {
          onSidebarChanged?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func togglePortsSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let tabID = context.workspaceTab?.id ?? store.selectedTabID
        let previousSidebarState = store.tabs.first { $0.id == tabID }?.sidebarState
        store.toggleSidebarMode(.ports, for: tabID)
        if store.tabs.first(where: { $0.id == tabID })?.sidebarState != previousSidebarState {
          onSidebarChanged?(tabID, context)
        }
        return succeeded(request.id)
      }
    }
  }

  private static func resolvedStore(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    context: ActionContextSnapshot
  ) -> WorkspaceTabStore {
    storeProviderForContext?(context) ?? storeProvider()
  }

  private nonisolated static func payloadString(
    _ key: String,
    in request: ActionRequest
  ) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private nonisolated static func workspaceTabNotFound() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      ))
  }

  private nonisolated static func offMainThreadFailure(actionID: ActionID) -> ActionDispatchResult {
    missingPayloadFailure(
      actionID: actionID,
      message: "Workspace tab actions must run on the main thread.",
      diagnosticCode: "workspace_tab_runtime_off_main_thread"
    )
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}
