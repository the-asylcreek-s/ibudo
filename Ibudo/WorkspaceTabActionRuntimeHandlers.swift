import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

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
  static func storeBacked(
    _ store: WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    closer: PaneCloser? = nil,
    reorderReporter: WorkspaceTabReorderReporter? = nil
  ) -> WorkspaceTabActionHandlers {
    storeBacked(
      storeProvider: { store },
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      focusPaneKeyboardOwner: nil,
      onFilesSidebarShown: onFilesSidebarShown,
      onSidebarChanged: onSidebarChanged,
      closer: closer,
      reorderReporter: reorderReporter
    )
  }

  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler? = nil,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    closer: PaneCloser? = nil,
    reorderReporter: WorkspaceTabReorderReporter? = nil
  ) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: createHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        focusPaneKeyboardOwner: focusPaneKeyboardOwner
      ),
      select: selectHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        focusPaneKeyboardOwner: focusPaneKeyboardOwner
      ),
      rename: renameHandler(storeProvider, storeProviderForContext: storeProviderForContext),
      close: closeHandler(),
      clearTitle: clearTitleHandler(storeProvider, storeProviderForContext: storeProviderForContext),
      closeAsync: closeAsyncHandler(closer),
      reorderAvailability: reorderAvailability(
        storeProvider, storeProviderForContext: storeProviderForContext),
      reorder: reorderHandler(
        storeProvider, storeProviderForContext: storeProviderForContext, reporter: reorderReporter),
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

  private static func createHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap?,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler?
  ) -> ActionHandler {
    { _, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.create")
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        let select = SessionPersistenceCoordinator.selectCreatedTabOnReplay
        let result = store.createTab(
          tabID: SessionPersistenceCoordinator.replayID("new_tab_id").map { WorkspaceTabID($0) },
          paneID: SessionPersistenceCoordinator.replayID("new_pane_id").map { PaneContentID($0) },
          slotID: SessionPersistenceCoordinator.replayID("new_slot_id").map { PaneSlotID($0) },
          select: select)
        if case .created(let tabID) = result,
          let tab = store.tabs.first(where: { $0.id == tabID })
        {
          for paneContent in tab.paneContents {
            terminalRuntimeBootstrap?.prepare(paneContent, in: tab.id)
          }
          if select {
            focusSelectedPane(
              in: tabID,
              store: store,
              context: context,
              focusPaneKeyboardOwner: focusPaneKeyboardOwner
            )
          }
        }
        return succeeded("workspace_tab.create")
      }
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

  private static func renameHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.rename")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.rename",
          message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id"
        )
      }
      guard let title = payloadString("title", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.rename",
          message: "Missing workspace tab title.",
          diagnosticCode: "missing_workspace_tab_title"
        )
      }

      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext,
          context: context
        )
        switch store.renameTab(WorkspaceTabID(id), title: title) {
        case .renamed:
          return succeeded("workspace_tab.rename")
        case .invalidTitle:
          return .unavailable(
            ActionUnavailable(
              reason: "Workspace tab title cannot be empty.",
              diagnosticCode: "invalid_workspace_tab_title"
            ))
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private static func clearTitleHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?
  ) -> ActionHandler {
    let actionID: ActionID = "workspace_tab.clear_title"
    return { request, context, _ in
      guard Thread.isMainThread else { return offMainThreadFailure(actionID: actionID) }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: actionID, message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id")
      }
      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider, storeProviderForContext: storeProviderForContext, context: context)
        guard store.clearTabTitle(WorkspaceTabID(id)) else { return workspaceTabNotFound() }
        return succeeded(actionID)
      }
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

  private static func reorderHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    reporter: WorkspaceTabReorderReporter?
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: request.id,
          message: "Missing workspace tab ID.", diagnosticCode: "missing_workspace_tab_id")
      }
      return MainActor.assumeIsolated {
        let store = resolvedStore(
          storeProvider,
          storeProviderForContext: storeProviderForContext, context: context)
        let destination = payloadString("before_workspace_tab_id", in: request).map {
          WorkspaceTabID($0)
        }
        let tabID = WorkspaceTabID(id)
        let oldPosition = store.tabs.firstIndex(where: { $0.id == tabID }).map { $0 + 1 }
        let result = store.reorderTab(tabID, before: destination)
        switch result {
        case .reordered, .unchanged:
          reporter?.record(
            tabID: tabID, beforeTabID: destination, workspaceID: context.workspace?.id,
            oldPosition: oldPosition,
            newPosition: store.tabs.firstIndex(where: { $0.id == tabID }).map { $0 + 1 },
            changed: result != .unchanged)
          return succeeded(request.id)
        case .notFound:
          return workspaceTabNotFound()
        }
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

  private static func closeAsyncHandler(_ closer: PaneCloser?) -> AsyncActionHandler {
    { request, _, confirmation, _ in
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.close", message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id")
      }
      guard let closer else {
        return .unavailable(
          ActionUnavailable(
            reason: "Close is unavailable.", diagnosticCode: "close_unavailable"))
      }
      return await closer.closeTab(WorkspaceTabID(id), confirmation: confirmation)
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

@MainActor
enum ManagedSSHExplicitClose {
  static var inProgress: ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "A close is in progress. Try again when it finishes.",
        diagnosticCode: "close_in_progress"))
  }

  static func persistedPaneIDs(in panes: [PaneContentRecord]) -> Set<PaneContentID> {
    Set(
      panes.filter {
        $0.sshTerminalContext?.serverResource != nil
          || $0.sshTerminalContext?.pendingServerConnection != nil
      }.map(\.id))
  }

  static func layoutIsCurrent(_ tab: WorkspaceTabRecord, in store: WorkspaceTabStore) -> Bool {
    guard let current = store.tabs.first(where: { $0.id == tab.id }) else { return false }
    return current.layoutState == tab.layoutState && current.focusState == tab.focusState
      && current.paneContents.map(\.id) == tab.paneContents.map(\.id)
      && current.paneContents.map { $0.sshTerminalContext?.launchIdentity }
        == tab.paneContents.map { $0.sshTerminalContext?.launchIdentity }
  }
}
