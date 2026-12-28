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
  public private(set) var isOpen = false {
    // With several views reading this, SwiftUI can redraw one before the new value is stored. That view
    // draws the old value and is not told again, so announce the change once more (IBD-840).
    didSet { withMutation(keyPath: \.isOpen) {} }
  }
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
  public internal(set) var feedback: String? {
    didSet { syncRenderModel() }
  }
  public private(set) var isActionListOpen = false
  public private(set) var actionListRow: RootSearchRow?
  public var actionListQuery = ""
  public private(set) var actionListSelectedIndex = 0 {
    didSet { syncDisabledActionFeedback() }
  }
  public private(set) var actionListSelectionScrollMotion = CommandPaletteSelectionScrollMotion()
  public private(set) var actionListActions: [RootSearchAction] = []
  public internal(set) var parentSearchFocusRequestToken = 0
  public internal(set) var stepState = PaletteStepState() {
    didSet {
      guard oldValue.scopeID != stepState.scopeID else { return }
      if stepState.scope == nil, holdScopeRelease { return }
      holdScopeRelease = false
      scopeChanged(stepState.scope)
    }
  }
  public private(set) var renderModel = CommandPaletteRenderModel(
    indexedResults: CommandPaletteIndexedResults(sections: []),
    selectedIndex: 0,
    feedback: nil
  )

  @ObservationIgnored let searchRows: @MainActor (RootSearchQuery) -> [RootSearchSection]
  @ObservationIgnored let searchState: CommandPaletteSearchState
  @ObservationIgnored public var hasPendingSearchSource: @MainActor () -> Bool = { false }
  /// Whether a typed query can wait on a slow source; when false the first publication is final.
  @ObservationIgnored public var expectsSlowSearchSource: @MainActor () -> Bool = { true }
  /// What the palette can search right now; decides which scope rows appear.
  @ObservationIgnored public var scopeFacts: @MainActor () -> PaletteScopeFacts = { .init() }
  /// Called when a scope opens (non-nil) or closes (nil), so the host can load its data.
  @ObservationIgnored public var scopeChanged: @MainActor (PaletteScope?) -> Void = { _ in }
  @ObservationIgnored public var prepareDispatchRequest:
    @MainActor (ActionRequest) -> ActionRequest = { $0 }
  /// Tells the user why an action was refused, once the palette is open again with its search.
  @ObservationIgnored public var presentRefusal:
    @MainActor (_ message: String, _ diagnosticCode: String) -> Void = { _, _ in }
  /// Called before the palette shows, also when a refused action opens it again.
  @ObservationIgnored public var willTakeKeyboard: @MainActor () -> Void = {}
  /// Called once the palette has opened, with the opening context already captured.
  @ObservationIgnored public var didOpen: @MainActor () -> Void = {}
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
  @ObservationIgnored let restoreFocus: @MainActor (ActionContextSnapshot) -> Void
  @ObservationIgnored let transfersFocusAfterSuccessfulDispatch: @MainActor (ActionRequest) -> Bool
  @ObservationIgnored let focusCoordinator: FocusTransitionCoordinator?
  @ObservationIgnored lazy var focusTransferLifecycle = CommandPaletteFocusTransferLifecycle(
    focusCoordinator: focusCoordinator,
    restoreFocus: restoreFocus
  )
  @ObservationIgnored private let currentFocusWindow: @MainActor () -> NSWindow?
  @ObservationIgnored let focusTraceRecorder: FocusTransitionTraceRecorder?
  @ObservationIgnored private let recordUsage: @MainActor (ActionID) -> Void
  @ObservationIgnored private let presentSuccessfulResult: @MainActor (ActionDispatchResult) -> Void
  @ObservationIgnored var indexedResults = CommandPaletteIndexedResults(sections: [])
  @ObservationIgnored private var openedFocusRestorationHandle: FocusRestorationHandle?
  @ObservationIgnored private var selectionScrollMotion = CommandPaletteSelectionScrollMotion()
  @ObservationIgnored var pendingDispatchTask: Task<Void, Never>?
  @ObservationIgnored var pendingDynamicConfirmationRetry: CommandPaletteDynamicConfirmationRetry?
  @ObservationIgnored var pendingDispatchCount = 0
  /// A scope's row ran: its data claim (e.g. history targets) outlives the closing palette until the dispatch finishes.
  @ObservationIgnored private var holdScopeRelease = false
  /// The scope a dispatch closed the palette from; a failed dispatch reopens the palette in it.
  @ObservationIgnored private var preservedStepState = PaletteStepState()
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

  /// A key binding passes `scope` to open straight into it.
  public func open(context: ActionContextSnapshot, scope: PaletteScope? = nil) {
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
    willTakeKeyboard()
    didOpen()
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
    stepState.reset()
    if let scope { stepState.enter(scope, from: "", byBinding: true) }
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
    stepState.reset()
    openedContext = nil
    openedFocusRestorationHandle = nil
    releaseSearchFieldKeyboard()
    traceSearchFieldOutlivingClose()
    if restoringFocus, let context {
      restoreCapturedFocus(
        context: context,
        handle: focusRestorationHandle,
        reason: .commandPaletteClosed
      )
    }
  }

  /// The closed palette's field stays in the window until the next render. If it kept the
  /// keyboard, a pane focused by the dispatched action would yield to it as a text field the
  /// user moved to (IBD-704), and typing would go into the closed palette.
  private func releaseSearchFieldKeyboard() {
    guard let window = currentFocusWindow(),
      let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
      editor.delegate is CommandPaletteFocusableNSTextField
    else { return }
    window.makeFirstResponder(nil)
  }

  /// IBD-704: once a closed palette stayed on screen, with keys going into its field. Records when
  /// the search field is still in the window well after the palette closed.
  private func traceSearchFieldOutlivingClose() {
    let generation = paletteSessionGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      guard let self, !self.isOpen, self.paletteSessionGeneration == generation,
        let window = self.currentFocusWindow(), let contentView = window.contentView,
        Self.containsSearchField(contentView)
      else { return }
      CommandPaletteFocusDiagnostics.recordLifecycle(
        "field_outlived_close",
        ["focus.window_first_responder": .string(
          window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")])
    }
  }

  private static func containsSearchField(_ view: NSView) -> Bool {
    view is CommandPaletteNSTextField || view.subviews.contains(where: containsSearchField)
  }

  /// Ends the claim held for a dispatched scope row, unless the palette has since opened a scope.
  func releaseHeldScope() {
    guard holdScopeRelease else { return }
    holdScopeRelease = false
    if stepState.scope == nil { scopeChanged(nil) }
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
    if enterSelectedScope() { return }
    guard let action = selectedRow?.primaryAction, !refuseIfDisabled(action) else {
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

    let action = rows[actionListSelectedIndex].action
    guard !refuseIfDisabled(action) else { return }
    dispatchAction(action, context: context, sourceRow: actionListRow)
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
    holdScopeRelease = stepState.scope != nil
    preservedStepState = stepState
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
      if pendingDispatchCount == 0 { releaseHeldScope() }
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
          else { return recordUsage(of: result, sourceRow: sourceRow) }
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
    guard dispatchSessionIsCurrent(paletteSessionGeneration, canceling: focusRestorationHandle)
    else { return recordUsage(of: result, sourceRow: sourceRow) }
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
      reportRefusal(of: request, unavailable.reason, unavailable.diagnosticCode)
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
      reportRefusal(of: request, failure.message, failure.diagnostic.diagnosticCode)
    }
  }

  /// Send Composer reports its own failures, except that the last send is still going or that the
  /// remote workspace refused before the composer was asked.
  private func reportRefusal(of request: ActionRequest, _ message: String, _ code: String) {
    guard request.id != "composer.send" || code == ComposerSendDiagnosticCode.sendPending.rawValue
      || ActionUnavailable(reason: message, diagnosticCode: code).isRemoteWorkspaceRefusal
    else { return }
    presentRefusal(message, code)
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

  /// An action still counts as used when it leaves the palette's workspace or tab, as a switch or a
  /// new tab does. Nothing else about its result applies there.
  func recordUsage(of result: ActionDispatchResult, sourceRow: RootSearchRow?) {
    guard case .succeeded(let receipt) = result else { return }
    recordUsageIfNeeded(receipt.actionID, sourceRow: sourceRow)
  }

  private func recordUsageIfNeeded(_ actionID: ActionID, sourceRow: RootSearchRow?) {
    // Pane IDs die with their pane, and a Recent section would reorder the panes.
    guard !SSHSecretInsertionActionID.contains(actionID), sourceRow?.kind != .pane else { return }
    // Dynamic results share dispatch commands, but their usage belongs to the selected item.
    if let sourceRow, sourceRow.usageID != sourceRow.actionID {
      recordUsage(sourceRow.usageID)
    } else {
      recordUsage(actionID)
    }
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
      showNoActionsFeedback()
      return
    }

    let secondaryActions = Self.listedSecondaryActions(for: selectedRow)
    let actions = Self.listedActions(for: selectedRow)
    guard !secondaryActions.isEmpty, !actions.isEmpty else {
      closeActionList()
      showNoActionsFeedback()
      return
    }

    actionListRow = selectedRow
    actionListActions = actions
    actionListQuery = ""
    actionListSelectedIndex = firstEnabledActionIndex
    isActionListOpen = true
    feedback = nil
    syncDisabledActionFeedback()
  }

  public func closeActionList() {
    clearDisabledActionFeedback()
    isActionListOpen = false
    actionListRow = nil
    actionListQuery = ""
    actionListSelectedIndex = 0
    actionListActions = []
  }

  public func dismissActionListFromOverlay() {
    closeActionListRequestingParentSearchFocus()
  }

  /// Hands the keyboard back to the search field after a closing popover took it from the field.
  public func requestSearchFocus() {
    guard isOpen, !isActionListOpen else { return }
    parentSearchFocusRequestToken += 1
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
    actionListSelectedIndex = firstEnabledActionIndex
    syncDisabledActionFeedback()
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

  var filteredActionListRows: [(index: Int, action: RootSearchAction)] {
    let normalizedQuery = actionListQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    return actionListActions.enumerated().compactMap { index, action in
      guard normalizedQuery.isEmpty || action.title.lowercased().contains(normalizedQuery) else {
        return nil
      }
      return (index, action)
    }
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
    willTakeKeyboard()
    isOpen = true
    // Re-entering the scope runs its load again, which the restored rows may depend on.
    stepState = preservedStepState
    // Dispatch released the field's keyboard; the field SwiftUI kept on screen asks for it back.
    parentSearchFocusRequestToken += 1
    self.query = query
    self.selectedIndex = selectedIndex
    feedback = nil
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
