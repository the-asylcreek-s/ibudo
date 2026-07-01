import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
extension WorkspaceTabActionHandlers {
  static func storeBacked(
    _ store: WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    onTabClosed: (@MainActor @Sendable (WorkspaceTabID) -> Void)? = nil
  ) -> WorkspaceTabActionHandlers {
    storeBacked(
      storeProvider: { store },
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      onTabClosed: onTabClosed
    )
  }

  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    onTabClosed: (@MainActor @Sendable (WorkspaceTabID) -> Void)? = nil
  ) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: createHandler(storeProvider, terminalRuntimeBootstrap: terminalRuntimeBootstrap),
      select: selectHandler(storeProvider, terminalRuntimeRegistry: terminalRuntimeRegistry),
      rename: renameHandler(storeProvider),
      close: closeHandler(
        storeProvider,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        onTabClosed: onTabClosed
      ),
      toggleSnippetsSidebarAvailability: { _, _ in .available },
      toggleSnippetsSidebar: toggleSnippetsSidebarHandler(storeProvider)
    )
  }

  private static func createHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap?
  ) -> ActionHandler {
    { _, _, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.create")
      }

      return MainActor.assumeIsolated {
        let store = storeProvider()
        let result = store.createTab()
        if case .created(let tabID) = result,
          let tab = store.tabs.first(where: { $0.id == tabID })
        {
          for paneContent in tab.paneContents {
            terminalRuntimeBootstrap?.prepare(paneContent, in: tab.id)
          }
        }
        return succeeded("workspace_tab.create")
      }
    }
  }

  private static func selectHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) -> ActionHandler {
    { request, _, _ in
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
        let store = storeProvider()
        let tabID = WorkspaceTabID(id)
        switch store.selectTab(tabID) {
        case .selected:
          focusCurrentTerminal(in: tabID, store: store, registry: terminalRuntimeRegistry)
          return succeeded("workspace_tab.select")
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private static func focusCurrentTerminal(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry?
  ) {
    guard
      let registry,
      let tab = store.tabs.first(where: { $0.id == tabID }),
      let paneID = tab.focusState.focusedPaneContentID,
      tab.paneContents.first(where: { $0.id == paneID })?.kind.isTerminalLike == true
    else {
      return
    }

    registry.focus(paneID)
  }

  private static func renameHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore
  ) -> ActionHandler {
    { request, _, _ in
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
        let store = storeProvider()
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

  private static func closeHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    onTabClosed: (@MainActor @Sendable (WorkspaceTabID) -> Void)?
  ) -> ActionHandler {
    { request, _, _ in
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
        let store = storeProvider()
        return closeWorkspaceTab(
          WorkspaceTabID(id),
          store: store,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          onTabClosed: onTabClosed
        )
      }
    }
  }

  private static func toggleSnippetsSidebarHandler(
    _ storeProvider: @escaping @MainActor () -> WorkspaceTabStore
  ) -> ActionHandler {
    { request, _, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: request.id)
      }

      return MainActor.assumeIsolated {
        let store = storeProvider()
        store.toggleSidebarMode(.snippets, for: store.selectedTabID)
        return succeeded(request.id)
      }
    }
  }

  static func closeWorkspaceTab(
    _ tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    onTabClosed: (@MainActor @Sendable (WorkspaceTabID) -> Void)? = nil
  ) -> ActionDispatchResult {
    let terminalPaneIDs = terminalPaneIDs(in: tabID, store: store)
    switch store.closeTab(tabID) {
    case .closed:
      for paneID in terminalPaneIDs {
        terminalRuntimeRegistry?.destroy(paneID)
      }
      onTabClosed?(tabID)
      return succeeded("workspace_tab.close")
    case .lastTabRejected:
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        ))
    case .notFound:
      return workspaceTabNotFound()
    }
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
