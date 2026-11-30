import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import Observation

public enum CommandPaletteNavigationIntent: Sendable {
  case previous
  case next
  case pageUp
  case pageDown
  case first
  case last
}

public enum CommandPalettePreDispatchFocusResult: Sendable, Equatable {
  case notRequired
  case restored
  case failed(ActionDispatchResult)
}

private func commandPaletteSelectionIndex(
  currentIndex: Int,
  rowCount: Int,
  pageStep: Int,
  intent: CommandPaletteNavigationIntent
) -> Int {
  guard rowCount > 1 else {
    return 0
  }

  let lastIndex = rowCount - 1
  let currentIndex = min(max(0, currentIndex), lastIndex)
  let pageStep = max(1, pageStep)

  switch intent {
  case .previous:
    return currentIndex == 0 ? lastIndex : currentIndex - 1
  case .next:
    return currentIndex == lastIndex ? 0 : currentIndex + 1
  case .pageUp:
    return max(0, currentIndex - pageStep)
  case .pageDown:
    return min(lastIndex, currentIndex + pageStep)
  case .first:
    return 0
  case .last:
    return lastIndex
  }
}

@MainActor
@Observable
public final class CommandPaletteController {
  public private(set) var isOpen = false
  public var query = "" {
    didSet {
      if RootSearchQuery(query).normalized != RootSearchQuery(oldValue).normalized {
        closeActionList()
      }
    }
  }
  public internal(set) var selectedIndex = 0 {
    didSet { syncRenderModel() }
  }
  public internal(set) var openedContext: ActionContextSnapshot?
  public internal(set) var results = RootSearchResult(sections: []) {
    didSet {
      indexedResults = CommandPaletteIndexedResults(sections: results.sections)
      syncRenderModel()
      validateActionList()
    }
  }
  public private(set) var feedback: String? {
    didSet { syncRenderModel() }
  }
  public private(set) var isActionListOpen = false
  public private(set) var actionListRow: RootSearchRow?
  public var actionListQuery = ""
  public private(set) var actionListSelectedIndex = 0
  public private(set) var actionListSelectionScrollMotion = CommandPaletteSelectionScrollMotion()
  public private(set) var actionListActions: [RootSearchAction] = []
  public private(set) var parentSearchFocusRequestToken = 0
  public private(set) var renderModel = CommandPaletteRenderModel(
    indexedResults: CommandPaletteIndexedResults(sections: []),
    selectedIndex: 0,
    feedback: nil
  )

  @ObservationIgnored let searchRows: @MainActor (RootSearchQuery) -> [RootSearchSection]
  @ObservationIgnored let searchState: CommandPaletteSearchState
  @ObservationIgnored public var hasPendingSearchSource: @MainActor () -> Bool = { false }
  @ObservationIgnored public var prepareDispatchRequest:
    @MainActor (ActionRequest) -> ActionRequest = { $0 }
  @ObservationIgnored private let dispatch:
    @MainActor (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) ->
      ActionDispatchResult
  @ObservationIgnored private let needsDispatchContextPreflight:
    @MainActor (ActionRequest, ActionContextSnapshot) -> Bool
  @ObservationIgnored private let dispatchContextPreflight:
    @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot
  @ObservationIgnored let dispatchAfterPreflight:
    @MainActor (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) async throws ->
      ActionDispatchResult?
  @ObservationIgnored private let supportsAsyncConfirmationRetry: Bool
  @ObservationIgnored private let restoreFocusBeforeAsyncDispatch:
    @MainActor (
      ActionRequest, ActionContextSnapshot, FocusRestorationHandle?
    ) -> CommandPalettePreDispatchFocusResult
  @ObservationIgnored private let confirmAction:
    @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Bool
  @ObservationIgnored let cancelDynamicConfirmation:
    @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Void
  @ObservationIgnored private let restoreFocus: @MainActor (ActionContextSnapshot) -> Void
  @ObservationIgnored let transfersFocusAfterSuccessfulDispatch: @MainActor (ActionRequest) -> Bool
  @ObservationIgnored let focusCoordinator: FocusTransitionCoordinator?
  @ObservationIgnored lazy var focusTransferLifecycle = CommandPaletteFocusTransferLifecycle(
    focusCoordinator: focusCoordinator,
    restoreFocus: restoreFocus
  )
  @ObservationIgnored private let currentFocusWindow: @MainActor () -> NSWindow?
  @ObservationIgnored private let focusTraceRecorder: FocusTransitionTraceRecorder?
  @ObservationIgnored private let recordUsage: @MainActor (ActionID) -> Void
  @ObservationIgnored private let presentSuccessfulResult: @MainActor (ActionDispatchResult) -> Void
  @ObservationIgnored var indexedResults = CommandPaletteIndexedResults(sections: [])
  @ObservationIgnored private var openedFocusRestorationHandle: FocusRestorationHandle?
  @ObservationIgnored private var selectionScrollMotion = CommandPaletteSelectionScrollMotion()
  @ObservationIgnored var pendingDispatchTask: Task<Void, Never>?
  @ObservationIgnored var pendingDynamicConfirmationRetry: CommandPaletteDynamicConfirmationRetry?
  @ObservationIgnored var pendingDispatchCount = 0
  @ObservationIgnored var pendingDispatchWaiters: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored var paletteSessionGeneration = 0

  public var openedCapturedOwner: FocusTransitionOwner? {
    openedFocusRestorationHandle?.capturedOwner
  }

  public init(
    searchRows: @escaping @MainActor (RootSearchQuery) -> [RootSearchSection],
    searchRowsAsync: CommandPaletteAsyncSearch? = nil,
    searchSourceIdentity: @escaping @MainActor () -> AnyHashable? = { nil },
    searchTrace: @escaping CommandPaletteSearchTrace = { _, _, _, _, _ in },
    dispatch: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult,
    needsDispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> Bool = { _, _ in false },
    dispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot = {
        _, context in context
      },
    dispatchAfterPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async throws ->
      ActionDispatchResult? = { _, _ in nil },
    restoreFocusBeforeAsyncDispatch:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, FocusRestorationHandle?
      ) -> CommandPalettePreDispatchFocusResult = { _, _, _ in .notRequired },
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void = { _ in },
    transfersFocusAfterSuccessfulDispatch:
      @escaping @MainActor (ActionRequest) -> Bool = { _ in false },
    focusCoordinator: FocusTransitionCoordinator? = nil,
    currentFocusWindow: @escaping @MainActor () -> NSWindow? = { nil },
    focusTraceRecorder: FocusTransitionTraceRecorder? = nil,
    presentSuccessfulResult:
      @escaping @MainActor (ActionDispatchResult) -> Void = { _ in },
    recordUsage: @escaping @MainActor (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    searchState = CommandPaletteSearchState(
      searchRowsAsync: searchRowsAsync, sourceIdentity: searchSourceIdentity, trace: searchTrace)
    self.dispatch = { request, context, _ in
      dispatch(request, context)
    }
    self.needsDispatchContextPreflight = needsDispatchContextPreflight
    self.dispatchContextPreflight = dispatchContextPreflight
    self.dispatchAfterPreflight = { request, context, _ in
      try await dispatchAfterPreflight(request, context)
    }
    self.supportsAsyncConfirmationRetry = false
    self.restoreFocusBeforeAsyncDispatch = restoreFocusBeforeAsyncDispatch
    self.confirmAction = { _, _, _ in false }
    self.cancelDynamicConfirmation = { _, _, _ in }
    self.restoreFocus = restoreFocus
    self.transfersFocusAfterSuccessfulDispatch = transfersFocusAfterSuccessfulDispatch
    self.focusCoordinator = focusCoordinator
    self.currentFocusWindow = currentFocusWindow
    self.focusTraceRecorder = focusTraceRecorder
    self.presentSuccessfulResult = presentSuccessfulResult
    self.recordUsage = recordUsage
  }

  public init(
    searchRows: @escaping @MainActor (RootSearchQuery) -> [RootSearchSection],
    searchRowsAsync: CommandPaletteAsyncSearch? = nil,
    searchSourceIdentity: @escaping @MainActor () -> AnyHashable? = { nil },
    searchTrace: @escaping CommandPaletteSearchTrace = { _, _, _, _, _ in },
    dispatchWithConfirmation:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
      ) -> ActionDispatchResult,
    needsDispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> Bool = { _, _ in false },
    dispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot = {
        _, context in context
      },
    dispatchAfterPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async throws ->
      ActionDispatchResult? = { _, _ in nil },
    dispatchAfterPreflightWithConfirmation:
      (
        @MainActor (
          ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
        ) async throws -> ActionDispatchResult?
      )? = nil,
    restoreFocusBeforeAsyncDispatch:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, FocusRestorationHandle?
      ) -> CommandPalettePreDispatchFocusResult = { _, _, _ in .notRequired },
    confirmAction:
      @escaping @MainActor (
        ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot
      ) -> Bool = { _, _, _ in false },
    cancelDynamicConfirmation:
      @escaping @MainActor (
        ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot
      ) -> Void = { _, _, _ in },
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void = { _ in },
    transfersFocusAfterSuccessfulDispatch:
      @escaping @MainActor (ActionRequest) -> Bool = { _ in false },
    focusCoordinator: FocusTransitionCoordinator? = nil,
    currentFocusWindow: @escaping @MainActor () -> NSWindow? = { nil },
    focusTraceRecorder: FocusTransitionTraceRecorder? = nil,
    presentSuccessfulResult:
      @escaping @MainActor (ActionDispatchResult) -> Void = { _ in },
    recordUsage: @escaping @MainActor (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    searchState = CommandPaletteSearchState(
      searchRowsAsync: searchRowsAsync, sourceIdentity: searchSourceIdentity, trace: searchTrace)
    self.dispatch = dispatchWithConfirmation
    self.needsDispatchContextPreflight = needsDispatchContextPreflight
    self.dispatchContextPreflight = dispatchContextPreflight
    self.dispatchAfterPreflight =
      dispatchAfterPreflightWithConfirmation
      ?? { request, context, _ in
        try await dispatchAfterPreflight(request, context)
      }
    self.supportsAsyncConfirmationRetry = dispatchAfterPreflightWithConfirmation != nil
    self.restoreFocusBeforeAsyncDispatch = restoreFocusBeforeAsyncDispatch
    self.confirmAction = confirmAction
    self.cancelDynamicConfirmation = cancelDynamicConfirmation
    self.restoreFocus = restoreFocus
    self.transfersFocusAfterSuccessfulDispatch = transfersFocusAfterSuccessfulDispatch
    self.focusCoordinator = focusCoordinator
    self.currentFocusWindow = currentFocusWindow
    self.focusTraceRecorder = focusTraceRecorder
    self.presentSuccessfulResult = presentSuccessfulResult
    self.recordUsage = recordUsage
  }

  public func open(context: ActionContextSnapshot) {
    guard !(isOpen && isActionListOpen) else {
      return
    }
    cancelPendingDynamicConfirmationRetry()
    closeActionList()
    focusTransferLifecycle.cancelAll(reason: .commandPaletteOpened)
    if let openedFocusRestorationHandle {
      focusCoordinator?.cancelRestorableFocusClaim(
        openedFocusRestorationHandle,
        reason: .commandPaletteOpened
      )
    }
    paletteSessionGeneration += 1
    searchState.openedWorkspaceIdentity = searchState.workspaceIdentity()
    openedContext = context
    openedFocusRestorationHandle = focusCoordinator?.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: currentFocusWindow(),
      actionContext: context,
      reason: .commandPaletteOpened
    )
    if openedFocusRestorationHandle == nil {
      recordFocusCapture(context)
    }
    isOpen = true
    parentSearchFocusRequestToken += 1
    focusCoordinator?.syncFocusPresentation(
      window: currentFocusWindow(),
      actionContext: context
    )
    query = ""
    selectedIndex = 0
    feedback = nil
    results = RootSearchResult(sections: [])
    refresh(trigger: .open)
  }

  public func close() {
    close(restoringFocus: true)
  }

  private func close(restoringFocus: Bool) {
    let context = openedContext
    let focusRestorationHandle = openedFocusRestorationHandle
    cancelPendingSearch()
    closeActionList()
    isOpen = false
    query = ""
    selectedIndex = 0
    openedContext = nil
    openedFocusRestorationHandle = nil
    results = RootSearchResult(sections: [])
    feedback = nil
    if restoringFocus, let context {
      restoreCapturedFocus(
        context: context,
        handle: focusRestorationHandle,
        reason: .commandPaletteClosed
      )
    }
  }

  public func updateQuery(_ value: String) {
    let previousSearchIdentity = RootSearchQuery(query).normalized
    query = value
    cancelPendingPrimaryActivation()
    feedback = nil
    guard RootSearchQuery(value).normalized != previousSearchIdentity else {
      return
    }
    selectedIndex = 0
    refresh(trigger: .input)
  }

  public func moveSelection(_ delta: Int) {
    guard !isActionListOpen else {
      return
    }
    pinSearchSelection()
    let rows = flatRows
    guard !rows.isEmpty else {
      selectedIndex = 0
      return
    }
    let nextIndex = max(0, min(rows.count - 1, selectedIndex + delta))
    guard nextIndex != selectedIndex else {
      return
    }
    publishSelectionScrollMotion(isAnimated: abs(nextIndex - selectedIndex) == 1)
    selectedIndex = nextIndex
    closeActionList()
  }

  public func moveSelection(
    _ intent: CommandPaletteNavigationIntent,
    pageStep: Int
  ) {
    guard !isActionListOpen else {
      return
    }
    pinSearchSelection()
    let previousIndex = selectedIndex
    let nextIndex = commandPaletteSelectionIndex(
      currentIndex: selectedIndex,
      rowCount: flatRows.count,
      pageStep: pageStep,
      intent: intent
    )
    publishSelectionScrollMotion(
      isAnimated: isAdjacentNonWrappingMovement(
        intent: intent,
        previousIndex: previousIndex,
        nextIndex: nextIndex
      )
    )
    selectedIndex = nextIndex
    syncRenderModel()
  }

  public func runSelected() {
    guard !isActionListOpen else {
      return
    }
    guard let context = openedContext else {
      return
    }
    guard !queuePrimaryActivationForPendingSearch() else {
      return
    }
    pinSearchSelection()
    guard let action = selectedRow?.primaryAction else {
      return
    }

    dispatchAction(action, context: context, sourceRow: selectedRow)
  }

  public func runActionListSelected() {
    guard let context = openedContext else {
      return
    }
    let rows = filteredActionListRows
    guard rows.indices.contains(actionListSelectedIndex) else {
      return
    }

    dispatchAction(rows[actionListSelectedIndex].action, context: context, sourceRow: actionListRow)
  }

  private func dispatchAction(
    _ action: RootSearchAction,
    context: ActionContextSnapshot,
    sourceRow: RootSearchRow?
  ) {
    guard searchState.workspaceIsCurrent, let actionID = action.actionID else {
      return
    }
    let preservedQuery = query
    let preservedSelectedIndex = selectedIndex
    let preservedResults = results
    let preservedFocusRestorationHandle = openedFocusRestorationHandle
    let dispatchSessionGeneration = paletteSessionGeneration
    let request = ActionRequest(
      id: actionID,
      payload: action.payload ?? [:]
    )
    close(restoringFocus: false)
    cancelPendingDynamicConfirmationRetry()
    pendingDispatchTask?.cancel()

    guard needsDispatchContextPreflight(request, context) else {
      dispatchAction(
        prepareDispatchRequest(request),
        context: context,
        focusRestorationHandle: preservedFocusRestorationHandle,
        preservedQuery: preservedQuery,
        preservedSelectedIndex: preservedSelectedIndex,
        preservedResults: preservedResults,
        sourceRow: sourceRow
      )
      return
    }

    pendingDispatchCount += 1
    let focusCoordinator = focusCoordinator
    pendingDispatchTask = Task { @MainActor [weak self] in
      guard let self else {
        if let preservedFocusRestorationHandle {
          focusCoordinator?.cancelRestorableFocusClaim(
            preservedFocusRestorationHandle,
            reason: .commandPaletteActionCompleted
          )
        }
        return
      }
      defer { dispatchDidFinish() }
      let context = await dispatchContextPreflight(request, context)
      do {
        try Task.checkCancellation()
        guard
          dispatchSessionIsCurrent(
            dispatchSessionGeneration,
            canceling: preservedFocusRestorationHandle)
        else { return }
        let request = prepareDispatchRequest(request)
        let focusResult = restoreFocusBeforeAsyncDispatch(
          request, context, preservedFocusRestorationHandle)
        let restoredFocusBeforeDispatch: Bool
        switch focusResult {
        case .notRequired:
          restoredFocusBeforeDispatch = false
        case .restored:
          restoredFocusBeforeDispatch = true
        case .failed(let result):
          handleDispatchResult(
            result,
            request: request,
            context: context,
            focusRestorationHandle: preservedFocusRestorationHandle,
            focusWasRestoredBeforeDispatch: true,
            preservedQuery: preservedQuery,
            preservedSelectedIndex: preservedSelectedIndex,
            preservedResults: preservedResults,
            sourceRow: sourceRow
          )
          return
        }
        if let result = try await dispatchAfterPreflight(request, context, .none) {
          try Task.checkCancellation()
          guard
            dispatchSessionIsCurrent(
              dispatchSessionGeneration,
              canceling: preservedFocusRestorationHandle)
          else { return }
          handleDispatchResult(
            result,
            request: request,
            context: context,
            focusRestorationHandle: preservedFocusRestorationHandle,
            focusWasRestoredBeforeDispatch: restoredFocusBeforeDispatch,
            preservedQuery: preservedQuery,
            preservedSelectedIndex: preservedSelectedIndex,
            preservedResults: preservedResults,
            sourceRow: sourceRow
          )
        } else {
          try Task.checkCancellation()
          guard
            dispatchSessionIsCurrent(
              dispatchSessionGeneration,
              canceling: preservedFocusRestorationHandle)
          else { return }
          dispatchAction(
            request,
            context: context,
            focusRestorationHandle: preservedFocusRestorationHandle,
            preservedQuery: preservedQuery,
            preservedSelectedIndex: preservedSelectedIndex,
            preservedResults: preservedResults,
            sourceRow: sourceRow
          )
        }
      } catch is CancellationError {
        cancelPreservedFocusRestoration(preservedFocusRestorationHandle)
        return
      } catch {
        cancelPreservedFocusRestoration(preservedFocusRestorationHandle)
        return
      }
    }
  }

  private func dispatchAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    focusRestorationHandle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool = false,
    preservedQuery: String,
    preservedSelectedIndex: Int,
    preservedResults: RootSearchResult,
    sourceRow: RootSearchRow?
  ) {
    handleDispatchResult(
      dispatch(request, context, .none),
      request: request,
      context: context,
      focusRestorationHandle: focusRestorationHandle,
      focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch,
      preservedQuery: preservedQuery,
      preservedSelectedIndex: preservedSelectedIndex,
      preservedResults: preservedResults,
      sourceRow: sourceRow
    )
  }

  func handleDispatchResult(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    focusRestorationHandle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool = false,
    preservedQuery: String,
    preservedSelectedIndex: Int,
    preservedResults: RootSearchResult,
    sourceRow: RootSearchRow?
  ) {
    guard searchState.workspaceIsCurrent else { return }
    switch result {
    case .succeeded(let receipt):
      presentSuccessfulResult(result)
      recordUsageIfNeeded(receipt.actionID, sourceRow: sourceRow)
      completeSuccessfulDispatchFocus(
        request: request,
        context: context,
        handle: focusRestorationHandle,
        focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch
      )
    case .unavailable(let unavailable):
      if !unavailable.isRemoteWorkspaceRefusal, restoreFocusAfterFailedTransferDispatch(
        request: request,
        context: context,
        handle: focusRestorationHandle,
        focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch
      ) {
        return
      }
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults,
        focusRestorationHandle: focusHandleForReopenedPalette(
          request: request,
          context: context,
          previousHandle: focusRestorationHandle,
          focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch))
      feedback = unavailable.reason
    case .requiresConfirmation(let prompt):
      let generation = paletteSessionGeneration
      let confirmed = confirmAction(prompt, request, context)
      guard dispatchSessionIsCurrent(generation, canceling: focusRestorationHandle) else { return }
      guard confirmed else {
        cancelDynamicConfirmation(prompt, request, context)
        restoreCapturedFocus(
          context: context,
          handle: focusRestorationHandle,
          reason: .commandPaletteActionCompleted
        )
        return
      }
      if supportsAsyncConfirmationRetry {
        retryAsyncConfirmation(
          prompt,
          request: request,
          context: context,
          focusRestorationHandle: focusRestorationHandle,
          focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch,
          preservedQuery: preservedQuery,
          preservedSelectedIndex: preservedSelectedIndex,
          preservedResults: preservedResults,
          sourceRow: sourceRow
        )
        return
      }
      switch dispatch(request, context, .confirmed(prompt.id)) {
      case .succeeded(let receipt):
        presentSuccessfulResult(.succeeded(receipt))
        recordUsageIfNeeded(receipt.actionID, sourceRow: sourceRow)
        completeSuccessfulDispatchFocus(
          request: request,
          context: context,
          handle: focusRestorationHandle,
          focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch
        )
      case .failed, .unavailable, .requiresConfirmation:
        restoreCapturedFocus(
          context: context,
          handle: focusRestorationHandle,
          reason: .commandPaletteActionCompleted
        )
      }
    case .failed(let failure):
      if restoreFocusAfterFailedTransferDispatch(
        request: request,
        context: context,
        handle: focusRestorationHandle,
        focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch
      ) {
        return
      }
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults,
        focusRestorationHandle: focusHandleForReopenedPalette(
          request: request,
          context: context,
          previousHandle: focusRestorationHandle,
          focusWasRestoredBeforeDispatch: focusWasRestoredBeforeDispatch))
      feedback = failure.message
    }
  }

  func cancelPreservedFocusRestoration(_ handle: FocusRestorationHandle?) {
    guard let handle else { return }
    focusCoordinator?.cancelRestorableFocusClaim(
      handle,
      reason: .commandPaletteActionCompleted
    )
  }

  func dispatchSessionIsCurrent(
    _ generation: Int,
    canceling focusRestorationHandle: FocusRestorationHandle?
  ) -> Bool {
    guard generation == paletteSessionGeneration, searchState.workspaceIsCurrent else {
      cancelPreservedFocusRestoration(focusRestorationHandle)
      return false
    }
    return true
  }

  private func focusHandleForReopenedPalette(
    request: ActionRequest,
    context: ActionContextSnapshot,
    previousHandle: FocusRestorationHandle?,
    focusWasRestoredBeforeDispatch: Bool
  ) -> FocusRestorationHandle? {
    guard focusWasRestoredBeforeDispatch else { return previousHandle }
    return focusCoordinator?.beginRestorableFocusClaim(
      owner: .commandPalette,
      window: currentFocusWindow(),
      actionContext: context,
      reason: .commandPaletteOpened,
      recordsDiagnostics: !SSHSecretInsertionActionID.contains(request.id)
    )
  }

  private func recordUsageIfNeeded(_ actionID: ActionID, sourceRow: RootSearchRow?) {
    guard !SSHSecretInsertionActionID.contains(actionID) else { return }
    // Dynamic results share dispatch commands, but their usage belongs to the selected item.
    recordUsage(sourceRow?.actionID == nil ? sourceRow?.usageID ?? actionID : actionID)
  }

  public func openActionList() {
    pinSearchSelection()
    guard !isActionListOpen else {
      return
    }
    guard !hasPendingSearch else {
      return
    }

    guard let selectedRow else {
      closeActionList()
      showUnavailableFeedback()
      return
    }

    let secondaryActions = Self.executableSecondaryActions(for: selectedRow)
    let actions = Self.executableActions(for: selectedRow)
    guard !secondaryActions.isEmpty, !actions.isEmpty else {
      closeActionList()
      showUnavailableFeedback()
      return
    }

    actionListRow = selectedRow
    actionListActions = actions
    actionListQuery = ""
    actionListSelectedIndex = 0
    isActionListOpen = true
    feedback = nil
  }

  public func closeActionList() {
    isActionListOpen = false
    actionListRow = nil
    actionListQuery = ""
    actionListSelectedIndex = 0
    actionListActions = []
  }

  private func recordFocusCapture(_ context: ActionContextSnapshot) {
    focusTraceRecorder?.recordCapture(
      attributes: focusTransitionAttributes(
        reason: "command_palette_opened",
        context: context,
        currentOwner: focusOwner(for: context),
        capturedOwner: focusOwner(for: context),
        restoredOwner: .null
      )
    )
  }

  private func recordFocusRestoreRequested(_ context: ActionContextSnapshot, reason: String) {
    focusTraceRecorder?.recordRestoreRequested(
      attributes: focusTransitionAttributes(
        reason: reason,
        context: context,
        currentOwner: .string("command_palette"),
        capturedOwner: focusOwner(for: context),
        restoredOwner: focusOwner(for: context)
      )
    )
  }

  func restoreCapturedFocus(
    context: ActionContextSnapshot,
    handle: FocusRestorationHandle?,
    reason: FocusTransitionReason
  ) {
    if let handle, let focusCoordinator {
      focusCoordinator.finishRestorableFocusClaim(handle, reason: reason)
      return
    }

    recordFocusRestoreRequested(context, reason: reason.rawValue)
    restoreFocus(context)
  }

  private func focusTransitionAttributes(
    reason: String,
    context: ActionContextSnapshot,
    currentOwner: RuntimeTraceAttributeValue,
    capturedOwner: RuntimeTraceAttributeValue,
    restoredOwner: RuntimeTraceAttributeValue
  ) -> [String: RuntimeTraceAttributeValue] {
    let keyboardOwnerPane = keyboardOwnerPane(for: currentOwner, context: context)
    return [
      "focus.reason": .string(reason),
      "focus.owner.current": currentOwner,
      "focus.owner.captured": capturedOwner,
      "focus.owner.restored": restoredOwner,
      "window.id": stringOrNull(context.focusedWindowID),
      "appkit.first_responder.class": .null,
      "appkit.first_responder.is_text_input": .null,
      "appkit.first_responder.has_marked_text": .null,
      "pane.focused.id": stringOrNull(keyboardOwnerPane?.id.rawValue),
      "pane.focused.kind": stringOrNull(keyboardOwnerPane?.kind.rawValue),
      "pane.selected.id": stringOrNull(context.selectedPane?.id.rawValue),
      "pane.selected.kind": stringOrNull(context.selectedPane?.kind.rawValue),
      "pane.delivery_target.id": stringOrNull(context.deliveryTargetPane?.id.rawValue),
      "pane.delivery_target.kind": stringOrNull(context.deliveryTargetPane?.kind.rawValue),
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

  private func focusOwner(for context: ActionContextSnapshot) -> RuntimeTraceAttributeValue {
    if context.keyboardOwnerPane?.kind.isTerminalLike == true {
      return .string("terminal")
    }
    if context.keyboardOwnerPane != nil {
      return .string("pane")
    }
    if context.modalState != nil {
      return .string("modal")
    }
    return .null
  }

  private func keyboardOwnerPane(
    for currentOwner: RuntimeTraceAttributeValue,
    context: ActionContextSnapshot
  ) -> PaneActionContext? {
    switch currentOwner {
    case .string("terminal"), .string("pane"):
      context.keyboardOwnerPane
    default:
      nil
    }
  }

  private func stringOrNull(_ value: String?) -> RuntimeTraceAttributeValue {
    value.map(RuntimeTraceAttributeValue.string) ?? .null
  }

  public func dismissActionListFromOverlay() {
    closeActionListRequestingParentSearchFocus()
  }

  public func closeActionListRequestingParentSearchFocus() {
    let shouldRequestFocus = isOpen && isActionListOpen
    closeActionList()
    if shouldRequestFocus {
      parentSearchFocusRequestToken += 1
    }
  }

  public func updateActionListQuery(_ value: String) {
    actionListQuery = value
    actionListSelectedIndex = 0
  }

  public func moveActionListSelection(_ delta: Int) {
    let rows = filteredActionListRows
    guard !rows.isEmpty else {
      actionListSelectedIndex = 0
      return
    }
    let nextIndex = max(0, min(rows.count - 1, actionListSelectedIndex + delta))
    guard nextIndex != actionListSelectedIndex else {
      return
    }
    publishActionListSelectionScrollMotion(
      isAnimated: abs(nextIndex - actionListSelectedIndex) == 1)
    actionListSelectedIndex = nextIndex
  }

  public func moveActionListSelection(
    _ intent: CommandPaletteNavigationIntent,
    pageStep: Int
  ) {
    let previousIndex = actionListSelectedIndex
    let nextIndex = commandPaletteSelectionIndex(
      currentIndex: actionListSelectedIndex,
      rowCount: filteredActionListRows.count,
      pageStep: pageStep,
      intent: intent
    )
    publishActionListSelectionScrollMotion(
      isAnimated: isAdjacentNonWrappingMovement(
        intent: intent,
        previousIndex: previousIndex,
        nextIndex: nextIndex
      )
    )
    actionListSelectedIndex = nextIndex
  }

  public func selectActionListRow(_ index: Int) {
    guard filteredActionListRows.indices.contains(index) else {
      return
    }
    actionListSelectedIndex = index
  }

  public var actionListRenderModel: CommandPaletteActionListRenderModel? {
    guard isActionListOpen, let actionListRow else {
      return nil
    }
    return CommandPaletteActionListRenderModel(
      capturedRow: actionListRow,
      actions: actionListActions,
      query: actionListQuery,
      selectedIndex: actionListSelectedIndex,
      selectionScrollMotion: actionListSelectionScrollMotion
    )
  }

  private static func executableActions(for row: RootSearchRow) -> [RootSearchAction] {
    ([row.primaryAction] + row.secondaryActions).filter { action in
      action.enabled && action.actionID != nil
    }
  }

  private static func executableSecondaryActions(for row: RootSearchRow) -> [RootSearchAction] {
    row.secondaryActions.filter { action in
      action.enabled && action.actionID != nil
    }
  }

  private var filteredActionListRows: [(index: Int, action: RootSearchAction)] {
    let normalizedQuery = actionListQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    return actionListActions.enumerated().compactMap { index, action in
      guard normalizedQuery.isEmpty || action.title.lowercased().contains(normalizedQuery) else {
        return nil
      }
      return (index, action)
    }
  }

  private func showUnavailableFeedback() {
    feedback = "Actions are not available yet."
  }

  private func restoreOpenState(
    context: ActionContextSnapshot,
    query: String,
    selectedIndex: Int,
    results: RootSearchResult,
    focusRestorationHandle: FocusRestorationHandle? = nil
  ) {
    openedContext = context
    openedFocusRestorationHandle = focusRestorationHandle
    isOpen = true
    self.query = query
    self.selectedIndex = selectedIndex
    self.results = results
    resumeSearchAfterFailedDispatch()
  }

  func syncRenderModel() {
    renderModel = CommandPaletteRenderModel(
      indexedResults: indexedResults,
      selectedIndex: selectedIndex,
      feedback: feedback,
      selectionScrollMotion: selectionScrollMotion,
      isSearching: searchState.isSearching
    )
  }

  private func publishSelectionScrollMotion(isAnimated: Bool) {
    selectionScrollMotion = CommandPaletteSelectionScrollMotion(
      sequence: selectionScrollMotion.sequence + 1,
      isAnimated: isAnimated
    )
  }

  private func publishActionListSelectionScrollMotion(isAnimated: Bool) {
    actionListSelectionScrollMotion = CommandPaletteSelectionScrollMotion(
      sequence: actionListSelectionScrollMotion.sequence + 1,
      isAnimated: isAnimated
    )
  }

  private func isAdjacentNonWrappingMovement(
    intent: CommandPaletteNavigationIntent,
    previousIndex: Int,
    nextIndex: Int
  ) -> Bool {
    switch intent {
    case .previous, .next:
      abs(nextIndex - previousIndex) == 1
    case .pageUp, .pageDown, .first, .last:
      false
    }
  }
}
