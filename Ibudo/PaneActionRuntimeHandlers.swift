import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

typealias PaneActionSurfaceLookup =
  @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
typealias PaneKeyboardFocusClaimer =
  @MainActor (WorkspaceTabID, PaneContentID, ActionContextSnapshot, FocusTransitionReason) ->
  ActionDispatchResult

private struct PaneActionRuntimeContext: @unchecked Sendable {
  let storeProvider: @MainActor () -> WorkspaceTabStore
  let storeProviderForContext: WorkspaceTabStoreForActionContextProvider?
  let terminalRuntimeBootstrap: TerminalRuntimeBootstrap?
  let terminalRuntimeRegistry: TerminalRuntimeRegistry?
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  /// Read per availability check, so a reloaded exit policy applies to the next one.
  let lastPaneExitPolicy: @MainActor () -> TerminalLastPaneExitPolicy
  let surfaceForTab: PaneActionSurfaceLookup
  let claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  let closer: PaneCloser?
  let creation: PaneCreation?
  let arrangement: PaneArrangement?
  let resizeStep: @MainActor () -> Int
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
      lastPaneExitPolicy: lastPaneExitPolicy,
      surfaceForTab: surfaceForTab,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      closer: closer,
      creation: creation,
      arrangement: arrangement,
      resizeStep: resizeStep,
      copyToPasteboard: copyToPasteboard
    )
  }
}

/// The border a `pane.resize_…` request moves: left and up are negative.
private struct PaneBorderMove {
  let axis: SerializedSplitAxis
  let points: Double

  /// Nil when the request names a distance that is not above zero.
  init?(_ request: ActionRequest, step: Int) {
    let sign: Double
    switch request.id {
    case "pane.resize_left": (axis, sign) = (.horizontal, -1)
    case "pane.resize_right": (axis, sign) = (.horizontal, 1)
    case "pane.resize_up": (axis, sign) = (.vertical, -1)
    default: (axis, sign) = (.vertical, 1)
    }
    switch request.payload["points"] {
    case nil: points = sign * Double(step)
    case .number(let value)? where value > 0 && value.isFinite: points = sign * value
    default: return nil
    }
  }

  static let invalidPoints = ActionUnavailable(
    reason: "points must be a number above 0.", diagnosticCode: "invalid_request")
}

@MainActor
extension PaneActionHandlers {
  static func storeBacked(
    store: WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    terminalRuntimeRegistry: TerminalRuntimeRegistry? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    lastPaneExitPolicy: @escaping @MainActor () -> TerminalLastPaneExitPolicy = { .default },
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer? = nil,
    closer: PaneCloser? = nil,
    creation: PaneCreation? = nil,
    arrangement: PaneArrangement? = nil,
    resizeStep: @escaping @MainActor () -> Int = { PaneResizeStep.default },
    titleOrderSender: @escaping @MainActor () -> TitleOrderSender? = { nil },
    askForTitle: @escaping @MainActor (String) -> String? = {
      AppShellTitleRenamePrompt.title(for: "Pane", currentTitle: $0)
    },
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    copyToPasteboard: @escaping @MainActor (String) -> Bool = PaneActionHandlers.copyToGeneralPasteboard
  ) -> PaneActionHandlers {
    storeBacked(
      storeProvider: { store },
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      lastPaneExitPolicy: lastPaneExitPolicy,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      closer: closer,
      creation: creation,
      arrangement: arrangement,
      resizeStep: resizeStep,
      titleOrderSender: titleOrderSender,
      askForTitle: askForTitle,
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
    lastPaneExitPolicy: @escaping @MainActor () -> TerminalLastPaneExitPolicy = { .default },
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer? = nil,
    closer: PaneCloser? = nil,
    creation: PaneCreation? = nil,
    arrangement: PaneArrangement? = nil,
    resizeStep: @escaping @MainActor () -> Int = { PaneResizeStep.default },
    titleOrderSender: @escaping @MainActor () -> TitleOrderSender? = { nil },
    askForTitle: @escaping @MainActor (String) -> String? = {
      AppShellTitleRenamePrompt.title(for: "Pane", currentTitle: $0)
    },
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    copyToPasteboard: @escaping @MainActor (String) -> Bool = PaneActionHandlers.copyToGeneralPasteboard
  ) -> PaneActionHandlers {
    let runtime = PaneActionRuntimeContext(
      storeProvider: storeProvider,
      storeProviderForContext: storeProviderForContext,
      terminalRuntimeBootstrap: terminalRuntimeBootstrap,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      lastPaneExitPolicy: lastPaneExitPolicy,
      surfaceForTab: surfaceForTab,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      closer: closer,
      creation: creation,
      arrangement: arrangement,
      resizeStep: resizeStep,
      copyToPasteboard: copyToPasteboard
    )

    let rename = titleHandlers(runtime, rename: true, sender: titleOrderSender)
    let clearTitle = titleHandlers(runtime, rename: false, sender: titleOrderSender)
    return PaneActionHandlers(
      newTerminalAvailability: focusedAvailability(runtime),
      newTerminal: creationHandler(
        runtime, "terminal.new_pane", .sameSlot, span: "pane.operation.new_terminal"),
      newTerminalAsync: creationAsyncHandler(
        runtime, .sameSlot, span: "pane.operation.new_terminal"),
      splitRightAvailability: focusedAvailability(runtime),
      splitRight: creationHandler(
        runtime, "pane.split_right", .splitRight, span: "pane.operation.split_right",
        direction: "right"),
      splitRightAsync: creationAsyncHandler(
        runtime, .splitRight, span: "pane.operation.split_right",
        direction: "right"),
      splitDownAvailability: focusedAvailability(runtime),
      splitDown: creationHandler(
        runtime, "pane.split_down", .splitBelow, span: "pane.operation.split_down",
        direction: "down"),
      splitDownAsync: creationAsyncHandler(
        runtime, .splitBelow, span: "pane.operation.split_down",
        direction: "down"),
      closeAvailability: closeAvailability(runtime),
      close: closeHandler(),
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
      moveLeft: arrangementHandler(runtime, .moveAdjacent(.left)),
      moveLeftAsync: arrangementAsyncHandler(runtime, .moveAdjacent(.left)),
      moveRightAvailability: adjacentAvailability(runtime, direction: .right),
      moveRight: arrangementHandler(runtime, .moveAdjacent(.right)),
      moveRightAsync: arrangementAsyncHandler(runtime, .moveAdjacent(.right)),
      moveUpAvailability: adjacentAvailability(runtime, direction: .up),
      moveUp: arrangementHandler(runtime, .moveAdjacent(.up)),
      moveUpAsync: arrangementAsyncHandler(runtime, .moveAdjacent(.up)),
      moveDownAvailability: adjacentAvailability(runtime, direction: .down),
      moveDown: arrangementHandler(runtime, .moveAdjacent(.down)),
      moveDownAsync: arrangementAsyncHandler(runtime, .moveAdjacent(.down)),
      reorderInSlotAvailability: arrangementAvailability(runtime),
      reorderInSlot: arrangementHandler(runtime, .reorderInSlot),
      reorderInSlotAsync: arrangementAsyncHandler(runtime, .reorderInSlot),
      moveToSlotAvailability: arrangementAvailability(runtime),
      moveToSlot: arrangementHandler(runtime, .moveToSlot),
      moveToSlotAsync: arrangementAsyncHandler(runtime, .moveToSlot),
      splitWithPaneAvailability: arrangementAvailability(runtime),
      splitWithPane: arrangementHandler(runtime, .splitWithPane),
      splitWithPaneAsync: arrangementAsyncHandler(runtime, .splitWithPane),
      focusInSlotAvailability: focusInSlotAvailability(runtime),
      focusInSlot: focusInSlotHandler(runtime),
      renameAvailability: focusedAvailability(runtime),
      rename: rename.sync,
      renameAsync: rename.async,
      openRenameModal: openRenameModalHandler(
        runtime, rename: rename.sync, askForTitle: askForTitle),
      clearTitleAvailability: focusedAvailability(runtime),
      clearTitle: clearTitle.sync,
      clearTitleAsync: clearTitle.async,
      resizeAvailability: resizeAvailability(runtime),
      resize: resizeHandler(runtime),
      balanceAvailability: balanceAvailability(runtime),
      balance: balanceHandler(runtime),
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
          lastPaneExitPolicy: runtime.lastPaneExitPolicy()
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
        switch WorkspaceTabGotoTarget.resolve(request: request, tabs: runtime.store().visibleTabs) {
        case .success:
          return .available
        case .failure(let unavailable):
          return .unavailable(unavailable)
        }
      }
    }
  }

  /// The sync handler of a creation action, for UI callbacks that cannot wait for the server.
  private static func creationHandler(
    _ runtime: PaneActionRuntimeContext, _ actionID: ActionID, _ placement: PaneCreatePlacement,
    span: String, direction: String? = nil
  ) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: span,
      additionalAttributes: { _ in direction.map { ["pane.direction": .string($0)] } ?? [:] },
      operation: { request, target, runtime, context, _ in
        startCreatePane(
          actionID: actionID, placement: placement, cwd: requestedFolder(request), target: target,
          context: context,
          store: runtime.store(), creation: runtime.creation,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus)
      }
    )
  }

  /// The async handler of a creation action: it answers once the pane is in the store, or refused.
  private static func creationAsyncHandler(
    _ runtime: PaneActionRuntimeContext, _ placement: PaneCreatePlacement,
    span: String, direction: String? = nil
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      let runtime = runtime.scoped(to: context)
      let store = runtime.store()
      let target = PaneActionTarget.resolve(request: request, context: context, store: store)
      let result = await createPane(
        actionID: request.id, placement: placement, cwd: requestedFolder(request),
        program: requestedProgram(request), target: target, context: context, store: store,
        creation: runtime.creation, claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus)
      return tracePaneOperation(
        runtimeTraceRecorder: runtime.runtimeTraceRecorder, spanName: span, actionID: request.id,
        context: context, target: target, store: store,
        additionalAttributes: direction.map { ["pane.direction": .string($0)] } ?? [:]
      ) { result }
    }
  }

  private nonisolated static func requestedFolder(_ request: ActionRequest) -> String? {
    if case .string(let folder) = request.payload["cwd"] { folder } else { nil }
  }

  private nonisolated static func requestedProgram(_ request: ActionRequest) -> String? {
    if case .string(let program) = request.payload["program"] { program } else { nil }
  }

  /// A close is a server command and so always dispatched async; the dispatch sites pick the
  /// async path from the descriptor.
  private static func closeHandler() -> ActionHandler {
    { _, _, _ in
      paneUnavailable(
        reason: "Close needs the async dispatch.", diagnosticCode: "close_requires_async")
    }
  }

  private static func closeAsyncHandler(_ runtime: PaneActionRuntimeContext) -> AsyncActionHandler {
    { request, context, confirmation, _ in
      let scoped = runtime.scoped(to: context)
      let target = PaneActionTarget.resolve(
        request: request, context: context, store: scoped.store())
      guard let tabID = target.tabID else {
        return paneUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      }
      guard let paneID = target.paneID else {
        return paneUnavailable(
          reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
      }
      guard let closer = scoped.closer else {
        return paneUnavailable(
          reason: "Close is unavailable.", diagnosticCode: "close_unavailable")
      }
      return await closer.close(pane: paneID, in: tabID, confirmation: confirmation)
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

  /// The sync handler of an arrangement action, for UI callbacks that cannot wait for the server.
  private static func arrangementHandler(
    _ runtime: PaneActionRuntimeContext, _ kind: PaneArrangementKind
  ) -> ActionHandler {
    tracedPaneHandler(
      runtime,
      spanName: arrangementSpanName(kind),
      additionalAttributes: arrangementTraceAttributes(kind),
      operation: { request, target, runtime, context, _ in
        startArrangePane(
          kind, request: request, target: target, context: context,
          arrangement: runtime.arrangement, surfaceForTab: runtime.surfaceForTab,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus)
      }
    )
  }

  /// The async handler of an arrangement action: it answers once the server did, or refused.
  private static func arrangementAsyncHandler(
    _ runtime: PaneActionRuntimeContext, _ kind: PaneArrangementKind
  ) -> AsyncActionHandler {
    { request, context, _, _ in
      let runtime = runtime.scoped(to: context)
      let store = runtime.store()
      let target = PaneActionTarget.resolve(request: request, context: context, store: store)
      let result: ActionDispatchResult
      if let tabID = target.tabID, !store.tabs.contains(where: { $0.id == tabID }) {
        result = paneUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
        )
      } else {
        result = await arrangePane(
          kind, request: request, target: target, context: context,
          arrangement: runtime.arrangement, surfaceForTab: runtime.surfaceForTab,
          claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus)
      }
      return tracePaneOperation(
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        spanName: arrangementSpanName(kind),
        actionID: request.id,
        context: context,
        target: target,
        store: store,
        additionalAttributes: arrangementTraceAttributes(kind)(request)
      ) { result }
    }
  }

  private nonisolated static func arrangementSpanName(_ kind: PaneArrangementKind) -> String {
    switch kind {
    case .moveToSlot: "pane.operation.move_to_slot"
    case .reorderInSlot: "pane.operation.reorder_in_slot"
    case .splitWithPane: "pane.operation.split_with_pane"
    case .moveAdjacent: "pane.operation.move"
    }
  }

  private nonisolated static func arrangementTraceAttributes(
    _ kind: PaneArrangementKind
  ) -> @Sendable (ActionRequest) -> [String: RuntimeTraceAttributeValue] {
    switch kind {
    case .moveToSlot:
      return moveToSlotTraceAttributes
    case .splitWithPane:
      return splitWithPaneTraceAttributes
    case .reorderInSlot:
      return { request in
        payloadInt("target_index", in: request).map { ["pane.target_index": .number(Double($0))] }
          ?? [:]
      }
    case .moveAdjacent(let direction):
      return { _ in ["pane.direction": .string(directionName(direction))] }
    }
  }

  private static func titleHandlers(
    _ runtime: PaneActionRuntimeContext, rename: Bool,
    sender: @escaping @MainActor () -> TitleOrderSender?
  ) -> (sync: ActionHandler, async: AsyncActionHandler) {
    let handlers = TitleOrderCommand.handlers(prepare: { request, context in
      let store = runtime.scoped(to: context).store()
      if case .unavailable(let refusal) = focusedPaneAvailability(
        request: request, context: context, store: store)
      {
        return .refused(.unavailable(refusal))
      }
      let tabID = PaneActionTarget.resolve(request: request, context: context, store: store).tabID
      guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
        return .refused(paneUnavailable(
          reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found"))
      }
      guard let paneID = targetPaneID(request: request, context: context, store: store, tab: tab) else {
        return .refused(paneUnavailable(
          reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane"))
      }
      guard rename else { return .send(.clearPaneTitle(paneID)) }
      guard let title = payloadString("title", in: request)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
        return .refused(paneUnavailable(reason: "Missing pane title.", diagnosticCode: "missing_pane_title"))
      }
      guard !title.isEmpty else {
        return .refused(paneUnavailable(reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title"))
      }
      return .send(.renamePane(paneID, title: title))
    }, sender: sender)
    let span = rename ? "pane.operation.rename" : "pane.operation.clear_title"
    return (
      tracedPaneHandler(runtime, spanName: span) {
        request, _, _, context, confirmation in handlers.sync(request, context, confirmation)
      },
      { request, context, confirmation, gate in
        let store = runtime.scoped(to: context).store()
        let target = PaneActionTarget.resolve(request: request, context: context, store: store)
        let result = try await handlers.async(request, context, confirmation, gate)
        return tracePaneOperation(
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          spanName: span, actionID: request.id, context: context, target: target, store: store
        ) { result }
      }
    )
  }

  /// Asks for the title after the dispatch is over, so the palette has closed by then.
  private static func openRenameModalHandler(
    _ runtime: PaneActionRuntimeContext, rename: @escaping ActionHandler,
    askForTitle: @escaping @MainActor (String) -> String?
  ) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.open_rename_modal") {
      request, target, runtime, context, _ in
      let tab = runtime.store().tabs.first { $0.id == target.tabID }
      guard let tab, let pane = tab.paneContents.first(where: { $0.id == target.paneID }) else {
        return paneUnavailable(
          reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
      }
      whenRunLoopIsIdle {
        guard let title = askForTitle(pane.effectiveTitle) else { return }
        let renaming = ActionRequest(
          id: "pane.rename",
          payload: [
            "workspace_tab_id": .string(tab.id.rawValue), "pane_id": .string(pane.id.rawValue),
            "title": .string(title),
          ])
        GestureFailurePresenter.report(rename(renaming, context, .none))
      }
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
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

  private static func resizeAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        guard let border = PaneBorderMove(request, step: 0) else {
          return .unavailable(PaneBorderMove.invalidPoints)
        }
        return borderAvailability(
          request: request, context: context, store: runtime.store(), axis: border.axis)
      }
    }
  }

  private static func resizeHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.resize") {
      request, target, runtime, _, _ in
      guard let border = PaneBorderMove(request, step: runtime.resizeStep()) else {
        return .unavailable(PaneBorderMove.invalidPoints)
      }
      return moveBorders(request, target: target, runtime: runtime) { surface, paneID in
        surface.moveDivider(beside: paneID, along: border.axis, by: border.points)
      }
    }
  }

  private static func balanceAvailability(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      MainActor.assumeIsolated {
        let runtime = runtime.scoped(to: context)
        return borderAvailability(
          request: request, context: context, store: runtime.store(), axis: nil)
      }
    }
  }

  private static func balanceHandler(_ runtime: PaneActionRuntimeContext) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.balance") {
      request, target, runtime, _, _ in
      moveBorders(request, target: target, runtime: runtime) { surface, _ in surface.balancePanes() }
    }
  }

  private static func moveBorders(
    _ request: ActionRequest, target: PaneActionTarget, runtime: PaneActionRuntimeContext,
    move: (BonsplitWorkspaceTabSurface, PaneContentID) -> PaneSurfaceOperationResult
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID, let paneID = target.paneID,
      let surface = runtime.surfaceForTab(tabID)
    else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard case .succeeded = move(surface, paneID) else {
      return .unavailable(noBorderToMove)
    }
    return succeeded(request.id)
  }

  private static func toggleMaximizeHandler(
    _ runtime: PaneActionRuntimeContext
  ) -> ActionHandler {
    tracedPaneHandler(runtime, spanName: "pane.operation.toggle_maximize") {
      _, target, runtime, context, _ in
      dispatchToggleMaximize(
        target: target,
        context: context,
        store: runtime.store(),
        arrangement: runtime.arrangement,
        claimPaneKeyboardFocus: runtime.claimPaneKeyboardFocus,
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
      tabs: runtime.store().visibleTabs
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
