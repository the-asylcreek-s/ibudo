import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

typealias PaneActionSurfaceLookup =
  @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
typealias PaneKeyboardFocusClaimer =
  @MainActor (WorkspaceTabID, PaneContentID, ActionContextSnapshot, FocusTransitionReason) ->
  ActionDispatchResult
typealias PaneKeyboardFocusStatusChecker =
  @MainActor (WorkspaceTabID, PaneContentID, ActionContextSnapshot) -> Bool
typealias PaneClosedHandler =
  @MainActor @Sendable (PaneContentID) -> Void

private struct PaneActionRuntimeContext: @unchecked Sendable {
  let storeProvider: @MainActor () -> WorkspaceTabStore
  let storeProviderForContext: WorkspaceTabStoreForActionContextProvider?
  let terminalRuntimeBootstrap: TerminalRuntimeBootstrap?
  let terminalRuntimeRegistry: TerminalRuntimeRegistry?
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  let activityEventStore: (any ActivityEventSink)?
  let lastPaneExitPolicy: TerminalLastPaneExitPolicy
  let surfaceForTab: PaneActionSurfaceLookup
  let claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  let isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker?
  let onPaneClosed: PaneClosedHandler?
  let onTabClosed: WorkspaceTabClosedHandler?
  let copyToPasteboard: @MainActor (String) -> Bool

  @MainActor
  func store() -> WorkspaceTabStore {
    storeProvider()
  }

  @MainActor
  func scoped(to context: ActionContextSnapshot) -> PaneActionRuntimeContext {
    let store = storeProviderForContext?(context) ?? storeProvider()
    return PaneActionRuntimeContext(
      storeProvider: { store },
      storeProviderForContext: nil,
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore,
      lastPaneExitPolicy: lastPaneExitPolicy,
      surfaceForTab: surfaceForTab,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      isPaneKeyboardFocused: isPaneKeyboardFocused,
      onPaneClosed: onPaneClosed,
      onTabClosed: onTabClosed,
      copyToPasteboard: copyToPasteboard
    )
  }
}

@MainActor
extension PaneActionHandlers {
  static func storeBacked(
    store: WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default,
    onPaneClosed: PaneClosedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer? = nil,
    isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker? = nil,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    copyToPasteboard: @escaping @MainActor (String) -> Bool = PaneActionHandlers.copyToGeneralPasteboard
  ) -> PaneActionHandlers {
    storeBacked(
      storeProvider: { store },
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore,
      lastPaneExitPolicy: lastPaneExitPolicy,
      onPaneClosed: onPaneClosed,
      onTabClosed: onTabClosed,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      isPaneKeyboardFocused: isPaneKeyboardFocused,
      surfaceForTab: surfaceForTab,
      copyToPasteboard: copyToPasteboard
    )
  }

  static func storeBacked(
    storeProvider: @escaping @MainActor () -> WorkspaceTabStore,
    storeProviderForContext: WorkspaceTabStoreForActionContextProvider? = nil,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default,
    onPaneClosed: PaneClosedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer? = nil,
    isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker? = nil,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    copyToPasteboard: @escaping @MainActor (String) -> Bool = PaneActionHandlers.copyToGeneralPasteboard
  ) -> PaneActionHandlers {
    let runtime = PaneActionRuntimeContext(
      storeProvider: storeProvider,
      storeProviderForContext: storeProviderForContext,
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore,
      lastPaneExitPolicy: lastPaneExitPolicy,
      surfaceForTab: surfaceForTab,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      isPaneKeyboardFocused: isPaneKeyboardFocused,
      onPaneClosed: onPaneClosed,
      onTabClosed: onTabClosed,
      copyToPasteboard: copyToPasteboard
    )

    return PaneActionHandlers(
      newTerminalAvailability: focusedAvailability(runtime),
      newTerminal: newTerminalHandler(runtime),
      splitRightAvailability: focusedAvailability(runtime),
      splitRight: splitRightHandler(runtime),
      splitDownAvailability: focusedAvailability(runtime),
      splitDown: splitDownHandler(runtime),
      closeAvailability: closeAvailability(runtime),
      close: closeHandler(runtime),
      closeAsync: closeAsyncHandler(runtime),
      focusAvailability: focusedAvailability(runtime),
      focus: focusHandler(runtime),
      focusLeftAvailability: focusAdjacentAvailability(runtime, direction: .left),
      focusLeft: focusAdjacentHandler(runtime, direction: .left),
      focusRightAvailability: focusAdjacentAvailability(runtime, direction: .right),
      focusRight: focusAdjacentHandler(runtime, direction: .right),
      focusUpAvailability: focusAdjacentAvailability(runtime, direction: .up),
      focusUp: focusAdjacentHandler(runtime, direction: .up),
      focusDownAvailability: focusAdjacentAvailability(runtime, direction: .down),
      focusDown: focusAdjacentHandler(runtime, direction: .down),
      moveLeftAvailability: adjacentAvailability(runtime, direction: .left),
      moveLeft: moveAdjacentHandler(runtime, direction: .left),
      moveRightAvailability: adjacentAvailability(runtime, direction: .right),
      moveRight: moveAdjacentHandler(runtime, direction: .right),
      moveUpAvailability: adjacentAvailability(runtime, direction: .up),
      moveUp: moveAdjacentHandler(runtime, direction: .up),
      moveDownAvailability: adjacentAvailability(runtime, direction: .down),
      moveDown: moveAdjacentHandler(runtime, direction: .down),
      reorderInSlotAvailability: arrangementAvailability(runtime),
      reorderInSlot: reorderInSlotHandler(runtime),
      moveToSlotAvailability: arrangementAvailability(runtime),
      moveToSlot: moveToSlotHandler(runtime),
      splitWithPaneAvailability: arrangementAvailability(runtime),
      splitWithPane: splitWithPaneHandler(runtime),
      focusInSlotAvailability: focusInSlotAvailability(runtime),
      focusInSlot: focusInSlotHandler(runtime),
      renameAvailability: focusedAvailability(runtime),
      rename: renameHandler(runtime),
      clearTitleAvailability: focusedAvailability(runtime),
      clearTitle: clearTitleHandler(runtime),
      toggleMaximizeAvailability: maximizeAvailability(runtime),
      toggleMaximize: toggleMaximizeHandler(runtime),
      copyIDAvailability: focusedAvailability(runtime),
      copyID: copyIDHandler(runtime),
      tabNextAvailability: tabNavigationAvailability(runtime, direction: 1),
      tabNext: tabNavigationHandler(runtime, offset: 1, navigation: "next"),
      tabPreviousAvailability: tabNavigationAvailability(runtime, direction: -1),
      tabPrevious: tabNavigationHandler(runtime, offset: -1, navigation: "previous"),
      tabGotoAvailability: tabGotoAvailability(runtime),
      tabGoto: tabGotoHandler(runtime)
    )
  }

  private static func focusedAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return focusedPaneAvailability(request: request, context: context, store: runtime.store())
      }
    }
  }

  private static func arrangementAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return arrangementAvailability(
          request: request, context: context, store: runtime.store(),
          surfaceForTab: runtime.surfaceForTab)
      }
    }
  }

  private static func closeAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return closeAvailability(
          request: request,
          context: context,
          store: runtime.store(),
          lastPaneExitPolicy: runtime.lastPaneExitPolicy
        )
      }
    }
  }

  private static func adjacentAvailability(
    _ runtime: PaneActionRuntimeContext,
    direction: NavigationDirection
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return adjacentPaneAvailability(
          request: request,
          direction: direction,
          context: context,
          store: runtime.store(),
          surfaceForTab: runtime.surfaceForTab
        )
      }
    }
  }

  private static func focusAdjacentAvailability(
    _ runtime: PaneActionRuntimeContext,
    direction: NavigationDirection
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return focusPaneNavigationAvailability(
          request: request,
          direction: direction,
          context: context,
          store: runtime.store(),
          surfaceForTab: runtime.surfaceForTab
        )
      }
    }
  }

  private static func focusInSlotAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return focusInSlotAvailability(
          request: request,
          context: context,
          store: runtime.store(),
          surfaceForTab: runtime.surfaceForTab
        )
      }
    }
  }

  private static func maximizeAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return maximizeAvailability(request: request, context: context, store: runtime.store())
      }
    }
  }

  private static func tabNavigationAvailability(
    _ runtime: PaneActionRuntimeContext,
    direction: Int
  ) -> ActionAvailabilityEvaluator {
    { _, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return workspaceTabNextAvailability(
          store: runtime.store(),
          context: context,
          direction: direction
        )
      }
    }
  }

  private static func tabGotoAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        switch WorkspaceTabGotoTarget.resolve(request: request, tabs: runtime.store().tabs) {
        case .success:
          return .available
        case .failure(let unavailable):
          return .unavailable(unavailable)
        }
      }
    }
  }

  private static func splitRightHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.split_right",
      additionalAttributes: { _ in ["pane.direction": .string("right")] },
      operation: { _, target, runtime, context, _ in
        dispatchSplitRight(
          target: target,
          context: context,
          store: runtime.store(),
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func newTerminalHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.new_terminal") {
      _, target, runtime, context, _ in
      dispatchNewTerminal(
        target: target,
        context: context,
        store: runtime.store(),
        terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap,
        claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
        surfaceForTab: runtime.surfaceForTab
      )
    }
  }

  private static func splitDownHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.split_down",
      additionalAttributes: { _ in ["pane.direction": .string("down")] },
      operation: { _, target, runtime, context, _ in
        dispatchSplitDown(
          target: target,
          context: context,
          store: runtime.store(),
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func closeHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.close") {
      _, target, runtime, context, confirmation in
      dispatchClose(
        target: target,
        context: context,
        store: runtime.store(),
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        activityEventStore: runtime.activityEventStore,
        lastPaneExitPolicy: runtime.lastPaneExitPolicy,
        confirmation: confirmation,
        managedSSHPaneIDs: runtime.terminalRuntimeBootstrap?.managedSSHPaneIDs(
          in: Set([target.paneID].compactMap { $0 })) ?? [],
        managedSSHCloseAcknowledged: SessionPersistenceCoordinator.replayingAcknowledgedClose,
        onPaneClosed: runtime.onPaneClosed,
        onTabClosed: runtime.onTabClosed,
        claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
        isPaneKeyboardFocused: runtime.isPaneKeyboardFocused,
        surfaceForTab: runtime.surfaceForTab
      )
    }
  }

  private static func closeAsyncHandler(_ runtime: PaneActionRuntimeContext) -> AsyncActionHandler {
    { request, context, confirmation, execute in
      let scoped = runtime.scoped(to: context)
      let store = scoped.store()
      let target = PaneActionTarget.resolve(request: request, context: context, store: store)
      let closeManagedSSH: (@MainActor (Set<PaneContentID>) async throws -> Void)?
      if let bootstrap = scoped.terminalRuntimeBootstrap {
        closeManagedSSH = { paneIDs in try await bootstrap.closeManagedSSH(paneIDs: paneIDs) }
      } else {
        closeManagedSSH = nil
      }
      return await dispatchCloseAcknowledged(
        target: target, context: context, store: store,
        terminalRuntimeRegistry: scoped.terminalRuntimeRegistry,
        runtimeTraceRecorder: scoped.runtimeTraceRecorder,
        activityEventStore: scoped.activityEventStore,
        lastPaneExitPolicy: scoped.lastPaneExitPolicy,
        confirmation: confirmation,
        managedSSHPaneIDs: scoped.terminalRuntimeBootstrap?.managedSSHPaneIDs(
          in: Set([target.paneID].compactMap { $0 })) ?? [],
        closeManagedSSH: closeManagedSSH,
        isContextCurrent: { runtime.store() === store },
        execute: execute,
        onPaneClosed: scoped.onPaneClosed, onTabClosed: scoped.onTabClosed,
        claimPaneKeyboardFocus: scoped.claimPaneKeyboardFocus,
        isPaneKeyboardFocused: scoped.isPaneKeyboardFocused,
        surfaceForTab: scoped.surfaceForTab)
    }
  }

  private static func focusHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.focus") { _, target, runtime, context, _ in
      if let claimPaneKeyboardFocus = runtime.claimPaneKeyboardFocus,
        let tabID = target.tabID,
        let paneID = target.paneID
      {
        return claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction)
      }
      return dispatchFocus(
        target: target,
        store: runtime.store(),
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
        surfaceForTab: runtime.surfaceForTab
      )
    }
  }

  private static func focusAdjacentHandler(
    _ runtime: PaneActionRuntimeContext,
    direction: NavigationDirection
  ) -> ActionHandler {
    directionalPaneHandler(
      runtime,
      spanName: "pane.operation.focus",
      direction: direction,
      operation: { direction, target, runtime, context in
        return dispatchFocusAdjacent(
          direction: direction,
          target: target,
          context: context,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func focusInSlotHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.focus_in_slot",
      additionalAttributes: { request in
        focusInSlotIndex(in: request).map {
          ["pane.slot_index": .number(Double($0))]
        } ?? [:]
      },
      operation: { request, target, runtime, context, _ in
        if let claimPaneKeyboardFocus = runtime.claimPaneKeyboardFocus,
          let index = focusInSlotIndex(in: request),
          let tabID = target.tabID,
          let paneID = target.paneID,
          let surface = runtime.surfaceForTab(tabID)
        {
          switch surface.focusInSlotTarget(index: index, from: paneID) {
          case .succeeded(let targetPaneID):
            switch claimPaneKeyboardFocus(tabID, targetPaneID, context, .paneFocusAction) {
            case .succeeded:
              return succeeded("pane.focus_in_slot")
            case .unavailable(let unavailable):
              return .unavailable(unavailable)
            case .requiresConfirmation(let prompt):
              return .requiresConfirmation(prompt)
            case .failed(let failure):
              return .failed(failure)
            }
          case .rejected(let code):
            return .unavailable(
              ActionUnavailable(
                reason: "Focus pane in slot was rejected.",
                diagnosticCode: code
              ))
          case .unavailable(let code):
            return paneUnavailable(
              reason: "Focus pane in slot is unavailable.", diagnosticCode: code)
          }
        }
        return dispatchFocusInSlot(
          request: request,
          target: target,
          store: runtime.store(),
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func moveAdjacentHandler(
    _ runtime: PaneActionRuntimeContext,
    direction: NavigationDirection
  ) -> ActionHandler {
    directionalPaneHandler(
      runtime,
      spanName: "pane.operation.move",
      direction: direction,
      operation: { direction, target, runtime, context in
        dispatchMoveAdjacent(
          direction: direction,
          target: target,
          context: context,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func reorderInSlotHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.reorder_in_slot",
      additionalAttributes: { request in
        payloadInt("target_index", in: request).map {
          ["pane.target_index": .number(Double($0))]
        } ?? [:]
      },
      operation: { request, target, runtime, context, _ in
        dispatchReorderInSlot(
          request: request,
          target: target,
          context: context,
          store: runtime.store(),
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func moveToSlotHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.move_to_slot",
      additionalAttributes: moveToSlotTraceAttributes,
      operation: { request, target, runtime, context, _ in
        dispatchMoveToSlot(
          request: request,
          target: target,
          context: context,
          store: runtime.store(),
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func splitWithPaneHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.split_with_pane",
      additionalAttributes: splitWithPaneTraceAttributes,
      operation: { request, target, runtime, context, _ in
        dispatchSplitWithPane(
          request: request,
          target: target,
          context: context,
          store: runtime.store(),
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func renameHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: "pane.operation.rename",
      additionalAttributes: { request in
        payloadString("title", in: request).map { ["pane.title": .string($0)] } ?? [:]
      },
      operation: { request, target, runtime, _, _ in
        dispatchRename(
          request: request,
          target: target,
          store: runtime.store(),
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          surfaceForTab: runtime.surfaceForTab
        )
      }
    )
  }

  private static func clearTitleHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.clear_title") { _, target, runtime, _, _ in
      dispatchClearTitle(
        target: target,
        store: runtime.store(),
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
        surfaceForTab: runtime.surfaceForTab
      )
    }
  }

  private static func copyIDHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.copy_id") { _, target, runtime, _, _ in
      dispatchCopyID(
        target: target,
        surfaceForTab: runtime.surfaceForTab,
        copy: runtime.copyToPasteboard
      )
    }
  }

  private static func toggleMaximizeHandler(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.toggle_maximize") {
      _, target, runtime, _, _ in
      dispatchToggleMaximize(
        target: target,
        store: runtime.store(),
        surfaceForTab: runtime.surfaceForTab
      )
    }
  }

  private static func directionalPaneHandler(
    _ runtime: PaneActionRuntimeContext,
    spanName: String,
    direction: NavigationDirection,
    operation:
      @escaping @MainActor (
        NavigationDirection, PaneActionTarget, PaneActionRuntimeContext, ActionContextSnapshot
      ) -> ActionDispatchResult
  ) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: spanName,
      additionalAttributes: { _ in ["pane.direction": .string(directionName(direction))] },
      operation: { _, target, runtime, context, _ in
        operation(direction, target, runtime, context)
      }
    )
  }

  private static func tracedPaneHandler(
    _ runtime: PaneActionRuntimeContext,
    spanName: String,
    additionalAttributes:
      @escaping @Sendable (ActionRequest) -> [String:
      RuntimeTraceAttributeValue] = { _ in [:] },
    operation:
      @escaping @MainActor (
        ActionRequest, PaneActionTarget, PaneActionRuntimeContext, ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult
  ) -> ActionHandler {
    { request, context, confirmation in
      guard Thread.isMainThread else {
        return paneOffMainThreadFailure(actionID: request.id)
      }
      return MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        let store = runtime.store()
        let target = PaneActionTarget.resolve(
          request: request,
          context: context,
          store: store
        )
        return tracePaneOperation(
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          spanName: spanName,
          actionID: request.id,
          context: context,
          target: target,
          store: store,
          additionalAttributes: additionalAttributes(request)
        ) {
          if let tabID = target.tabID, !store.tabs.contains(where: { $0.id == tabID }) {
            return paneUnavailable(
              reason: "Workspace tab was not found.",
              diagnosticCode: "workspace_tab_not_found"
            )
          }
          return operation(request, target, runtime, context, confirmation)
        }
      }
    }
  }

  private static func tabNavigationHandler(
    _ runtime: PaneActionRuntimeContext,
    offset: Int,
    navigation: String
  ) -> ActionHandler {
    tracedWorkspaceTabHandler(runtime, navigation: navigation) { _, context, runtime in
      selectAdjacentTab(
        store: runtime.store(),
        context: context,
        offset: offset,
        terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
        claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus
      )
    }
  }

  private static func tabGotoHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedWorkspaceTabHandler(
      runtime,
      navigation: "goto",
      additionalAttributes: tabGotoTraceAttributes,
      operation: { request, context, runtime in
        selectIndexedTab(
          store: runtime.store(),
          request: request,
          context: context,
          terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus
        )
      }
    )
  }

  private static func tabGotoTraceAttributes(
    request: ActionRequest,
    runtime: PaneActionRuntimeContext
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [:]
    if case .number(let requestedIndex)? = request.payload["index"] {
      attributes["workspace_tab.index"] = .number(requestedIndex)
    }
    if case .success(let tab) = WorkspaceTabGotoTarget.resolve(
      request: request,
      tabs: runtime.store().tabs
    ) {
      attributes["workspace_tab.resolved_id"] = .string(tab.id.rawValue)
    }
    return attributes
  }

  private static func tracedWorkspaceTabHandler(
    _ runtime: PaneActionRuntimeContext,
    navigation: String,
    additionalAttributes:
      @escaping @MainActor (
        ActionRequest, PaneActionRuntimeContext
      ) -> [String: RuntimeTraceAttributeValue] = { _, _ in [:] },
    operation:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, PaneActionRuntimeContext
      ) -> ActionDispatchResult
  ) -> ActionHandler {
    { request, context, _ in
      guard Thread.isMainThread else {
        return paneOffMainThreadFailure(actionID: request.id)
      }
      return MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        var traceAttributes = [
          "workspace_tab.navigation": RuntimeTraceAttributeValue.string(navigation)
        ]
        traceAttributes.merge(additionalAttributes(request, runtime)) { _, new in new }
        return traceWorkspaceTabOperation(
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          spanName: "workspace_tab.operation.navigate",
          actionID: request.id,
          context: context,
          additionalAttributes: traceAttributes
        ) {
          operation(request, context, runtime)
        }
      }
    }
  }

  private nonisolated static func moveToSlotTraceAttributes(
    _ request: ActionRequest
  ) -> [String: RuntimeTraceAttributeValue] {
    var traceAttributes: [String: RuntimeTraceAttributeValue] = [:]
    if let targetSlotID = payloadString("target_slot_id", in: request) {
      traceAttributes["pane.target_slot_id"] = .string(targetSlotID)
    }
    if let targetIndex = payloadInt("target_index", in: request) {
      traceAttributes["pane.target_index"] = .number(Double(targetIndex))
    }
    return traceAttributes
  }

  private nonisolated static func splitWithPaneTraceAttributes(
    _ request: ActionRequest
  ) -> [String: RuntimeTraceAttributeValue] {
    var traceAttributes: [String: RuntimeTraceAttributeValue] = [:]
    if let targetSlotID = payloadString("target_slot_id", in: request) {
      traceAttributes["pane.target_slot_id"] = .string(targetSlotID)
    }
    if let edge = payloadString("edge", in: request) {
      traceAttributes["pane.edge"] = .string(edge)
    }
    return traceAttributes
  }
}
