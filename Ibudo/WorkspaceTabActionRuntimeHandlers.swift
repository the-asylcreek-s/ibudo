import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

typealias WorkspaceTabStoreForActionContextProvider =
  @MainActor @Sendable (ActionContextSnapshot) -> WorkspaceTabStore?
typealias WorkspaceTabClosedHandler =
  @MainActor @Sendable (WorkspaceTabID, [PaneContentID]) -> Void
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
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    reorderReporter: WorkspaceTabReorderReporter? = nil
  ) -> WorkspaceTabActionHandlers {
    storeBacked(
      storeProvider: { store },
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      focusPaneKeyboardOwner: nil,
      onFilesSidebarShown: onFilesSidebarShown,
      onSidebarChanged: onSidebarChanged,
      onTabClosed: onTabClosed,
      reorderReporter: reorderReporter
    )
  }

  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    focusPaneKeyboardOwner: WorkspaceTabPaneFocusHandler? = nil,
    onFilesSidebarShown: WorkspaceTabFilesSidebarShownHandler? = nil,
    onSidebarChanged: WorkspaceTabSidebarChangedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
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
      close: closeHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        onTabClosed: onTabClosed
      ),
      clearTitle: clearTitleHandler(storeProvider, storeProviderForContext: storeProviderForContext),
      closeAsync: closeAsyncHandler(
        storeProvider,
        storeProviderForContext: storeProviderForContext,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        onTabClosed: onTabClosed
      ),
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

  private static func closeHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap?,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    onTabClosed: WorkspaceTabClosedHandler?
  ) -> ActionHandler {
    { request, context, confirmation in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.close")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.close",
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
        return closeWorkspaceTab(
          WorkspaceTabID(id),
          store: store,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          confirmation: confirmation,
          onTabClosed: onTabClosed,
          managedSSHPaneIDs: terminalRuntimeBootstrap?.managedSSHPaneIDs(
            in: Set(terminalPaneIDs(in: WorkspaceTabID(id), store: store))) ?? [],
          managedSSHCloseAcknowledged: SessionPersistenceCoordinator.replayingAcknowledgedClose
        )
      }
    }
  }

  private static func closeAsyncHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider?,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap?,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    onTabClosed: WorkspaceTabClosedHandler?
  ) -> AsyncActionHandler {
    { request, context, confirmation, execute in
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.close", message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id")
      }
      let store = resolvedStore(
        storeProvider, storeProviderForContext: storeProviderForContext, context: context)
      let paneIDs = Set(terminalPaneIDs(in: WorkspaceTabID(id), store: store))
      let closeManagedSSH: (@MainActor (Set<PaneContentID>) async throws -> Void)?
      if let terminalRuntimeBootstrap {
        closeManagedSSH = { paneIDs in
          try await terminalRuntimeBootstrap.closeManagedSSH(paneIDs: paneIDs)
        }
      } else {
        closeManagedSSH = nil
      }
      return await closeWorkspaceTabAcknowledged(
        WorkspaceTabID(id), store: store, terminalRuntimeRegistry: terminalRuntimeRegistry,
        confirmation: confirmation, onTabClosed: onTabClosed,
        managedSSHPaneIDs: terminalRuntimeBootstrap?.managedSSHPaneIDs(in: paneIDs) ?? [],
        isContextCurrent: { storeProvider() === store }, execute: execute,
        closeManagedSSH: closeManagedSSH)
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

  static func closeWorkspaceTab(
    _ tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    confirmation: ActionDispatchConfirmation = .none,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    managedSSHPaneIDs: Set<PaneContentID> = [],
    preflightOnly: Bool = false,
    managedSSHCloseAcknowledged: Bool = false
  ) -> ActionDispatchResult {
    guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
      return workspaceTabNotFound()
    }
    if !preflightOnly, !managedSSHCloseAcknowledged,
      let overlap = overlappingTabClose(tab, store: store)
    {
      return overlap
    }
    guard store.tabs.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        )
      )
    }
    let terminalPaneIDs = terminalPaneIDs(in: tabID, store: store)
    if let terminalRuntimeRegistry {
      var firstPrompt: ActionConfirmationPrompt?
      var firstFailure: TerminalRuntimeFailure?
      if case .none = confirmation {
        for paneID in terminalPaneIDs {
          terminalRuntimeRegistry.resetUserClosePreflight(paneID)
        }
      }
      for paneID in terminalPaneIDs {
        let reason: TerminalCloseReason
        switch confirmation {
        case .confirmed(let confirmationID)
        where terminalRuntimeRegistry.pendingUserCloseConfirmationID(for: paneID)
          == confirmationID:
          reason = .userConfirmed(confirmationID)
        case .none, .confirmed:
          reason = .userRequested
        }
        switch terminalRuntimeRegistry.preflightUserClose(paneID, reason: reason) {
        case .closed, .notRunning:
          break
        case .requiresConfirmation(let prompt):
          firstPrompt = firstPrompt ?? prompt
        case .failed(let failure):
          firstFailure = firstFailure ?? failure
        }
      }
      if let firstFailure {
        for paneID in terminalPaneIDs {
          terminalRuntimeRegistry.resetUserClosePreflight(paneID)
        }
        return .failed(
          ActionDispatchFailure(
            message: "Terminal close failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "workspace_tab.close",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Terminal close failed.",
              diagnosticCode: firstFailure.code.rawValue
            )
          )
        )
      }
      if let firstPrompt {
        return .requiresConfirmation(firstPrompt)
      }
    }
    if preflightOnly { return succeeded("workspace_tab.close") }
    let managedPaneIDs = managedSSHPaneIDs.union(
      ManagedSSHExplicitClose.persistedPaneIDs(
        in: store.tabs.first { $0.id == tabID }?.paneContents ?? []))
    if !managedSSHCloseAcknowledged && !managedPaneIDs.isEmpty {
      return ManagedSSHExplicitClose.failure(actionID: "workspace_tab.close")
    }
    switch store.closeTab(tabID) {
    case .closed:
      for paneID in terminalPaneIDs {
        _ = terminalRuntimeRegistry?.commitUserClose(paneID)
        terminalRuntimeRegistry?.destroy(paneID)
      }
      onTabClosed?(tabID, terminalPaneIDs)
      return succeeded("workspace_tab.close")
    case .lastTabRejected:
      for paneID in terminalPaneIDs {
        terminalRuntimeRegistry?.resetUserClosePreflight(paneID)
      }
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        ))
    case .notFound:
      for paneID in terminalPaneIDs {
        terminalRuntimeRegistry?.resetUserClosePreflight(paneID)
      }
      return workspaceTabNotFound()
    }
  }

  static func closeWorkspaceTabAcknowledged(
    _ tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    confirmation: ActionDispatchConfirmation = .none,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    managedSSHPaneIDs: Set<PaneContentID>,
    isContextCurrent: @MainActor () -> Bool = { true },
    execute: ActionDispatchExecutor = { $0() },
    closeManagedSSH: (@MainActor (Set<PaneContentID>) async throws -> Void)?
  ) async -> ActionDispatchResult {
    guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
      return workspaceTabNotFound()
    }
    if let overlap = overlappingTabClose(tab, store: store) { return overlap }
    let managedPaneIDs = managedSSHPaneIDs.union(
      ManagedSSHExplicitClose.persistedPaneIDs(in: tab.paneContents))
    let targets = Set(tab.paneContents.map(\.id))
    let closeState = store.managedSSHCloseState
    closeState.begin(.tab(tabID), covering: targets, managedPaneIDs: managedPaneIDs)
    defer { closeState.end(.tab(tabID), covering: targets, managedPaneIDs: managedPaneIDs) }
    let preflight = execute {
      closeWorkspaceTab(
        tabID, store: store, terminalRuntimeRegistry: terminalRuntimeRegistry,
        confirmation: confirmation, onTabClosed: onTabClosed,
        managedSSHPaneIDs: managedPaneIDs, preflightOnly: !managedPaneIDs.isEmpty)
    }
    guard !managedPaneIDs.isEmpty, case .succeeded = preflight else { return preflight }
    guard let closeManagedSSH else {
      return ManagedSSHExplicitClose.failure(actionID: "workspace_tab.close")
    }
    let selectedTabID = store.selectedTabID
    do {
      try Task.checkCancellation()
      try await closeManagedSSH(managedPaneIDs)
      try Task.checkCancellation()
    } catch {
      return ManagedSSHExplicitClose.failure(actionID: "workspace_tab.close", error: error)
    }
    guard isContextCurrent(), selectedTabID == store.selectedTabID,
      ManagedSSHExplicitClose.layoutIsCurrent(tab, in: store)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab changed while closing.",
          diagnosticCode: "stale_workspace_tab_close"))
    }
    return execute {
      closeWorkspaceTab(
        tabID, store: store, terminalRuntimeRegistry: terminalRuntimeRegistry,
        confirmation: confirmation, onTabClosed: onTabClosed,
        managedSSHPaneIDs: managedPaneIDs, managedSSHCloseAcknowledged: true)
    }
  }

  private static func overlappingTabClose(
    _ tab: WorkspaceTabRecord, store: WorkspaceTabStore
  ) -> ActionDispatchResult? {
    let closeState = store.managedSSHCloseState
    // A split made while the earlier close runs adds panes it will not close.
    if closeState.covers(.tab(tab.id)),
      closeState.coveredPaneIDs.isSuperset(of: tab.paneContents.map(\.id))
    {
      return succeeded("workspace_tab.close")
    }
    if !closeState.coveredPaneIDs.isDisjoint(with: tab.paneContents.map(\.id)) {
      return ManagedSSHExplicitClose.inProgress
    }
    return nil
  }

  private static func terminalPaneIDs(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> [PaneContentID] {
    store.tabs
      .first { $0.id == tabID }?
      .paneContents
      .filter { $0.kind.isTerminalLike }
      .map(\.id) ?? []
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

  static func failure(actionID: ActionID, error: Error? = nil) -> ActionDispatchResult {
    let cause = error as? ManagedSSHConnectionRuntime.CloseFailure
    let message =
      cause?.message ?? "The SSH owner has not acknowledged closing. The layout was kept."
    return .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID, domain: .system, severity: .error, recovery: .retryable,
          message: message,
          diagnosticCode: cause?.code ?? "managed_ssh_close_unconfirmed")))
  }
}
