import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import SwiftUI

@MainActor
struct BrowserPaneRendererActionEndpoint {
  let paneID: PaneContentID
  let runtimeHandle: BrowserRuntimeHandle?
  let addressFocusRegistry: BrowserAddressFieldFocusRegistry

  var focusedWindowID: String? {
    if let runtimeHandle {
      guard let window = runtimeHandle.webView.hostView.window else { return nil }
      return String(window.windowNumber)
    }
    return addressFocusRegistry.windowID(for: paneID)
  }

  func canDispatch(
    _ request: ActionRequest,
    using availability: (ActionRequest, String) -> Bool
  ) -> Bool {
    guard let focusedWindowID else { return false }
    return availability(request, focusedWindowID)
  }

  func dispatch(
    _ request: ActionRequest,
    using actionDispatch: (ActionRequest, String) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard let focusedWindowID else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser renderer is no longer attached to a window.",
          diagnosticCode: "browser_renderer_window_missing"))
    }
    return actionDispatch(request, focusedWindowID)
  }
}

@MainActor
final class BrowserRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let browserRuntimeStore: BrowserRuntimeStore
  private let pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  private let addressFocusRegistry: BrowserAddressFieldFocusRegistry
  private let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  private let canRecordRuntimeFailure: @MainActor () -> Bool

  init(
    workspaceStore: WorkspaceStore,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    browserRuntimeStore: BrowserRuntimeStore,
    pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests,
    addressFocusRegistry: BrowserAddressFieldFocusRegistry,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    canRecordRuntimeFailure: @escaping @MainActor () -> Bool = { true }
  ) {
    self.workspaceStore = workspaceStore
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.browserRuntimeStore = browserRuntimeStore
    self.pendingWebViewFocusRequests = pendingWebViewFocusRequests
    self.addressFocusRegistry = addressFocusRegistry
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.canRecordRuntimeFailure = canRecordRuntimeFailure
  }

  func hasPendingWebViewFocus(for paneID: PaneContentID) -> Bool {
    pendingWebViewFocusRequests.contains(paneID)
  }

  func bindMainWindow(_ window: NSWindow) {
    addressFocusRegistry.bindMainWindow(window)
  }

  func attemptPendingWebViewFocus(
    for paneID: PaneContentID
  ) -> BrowserWebViewFocusOutcome? {
    guard pendingWebViewFocusRequests.contains(paneID) else {
      return nil
    }
    guard let handle = browserRuntimeStore.handle(for: paneID) else {
      return nil
    }
    let window = handle.webView.hostView.window
    guard !browserRuntimeFocusWouldStealBrowserAddressTextInput(paneID: paneID, in: window),
      pendingWebViewFocusRequests.isCurrent(paneID, window: window)
    else { return nil }
    let outcome = handle.webView.focus()
    if outcome == .focused {
      pendingWebViewFocusRequests.didRealize(paneID, window: handle.webView.hostView.window)
    }
    return outcome
  }

  func reconcileRuntimes() {
    browserRuntimeStore.reconcile(livePaneContentIDs: liveBrowserPaneContentIDs())
  }

  func scheduleRuntimeReconcile() {
    Task { @MainActor in
      reconcileRuntimes()
    }
  }

  func releaseRuntime(for paneID: PaneContentID) {
    browserRuntimeStore.releaseHandle(for: paneID)
  }

  func paneContentRenderer(
    dispatch: @escaping @MainActor (ActionRequest, String) -> ActionDispatchResult,
    canDispatch: @escaping @MainActor (ActionRequest, String) -> Bool,
    attemptPendingFocus: @escaping @MainActor (PaneContentID) -> BrowserWebViewFocusOutcome?
  ) -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self else {
        return AnyView(
          BrowserRuntimePaneBridge(
            request: request,
            runtimeHandle: nil,
            dispatch: { _ in
              .unavailable(
                ActionUnavailable(
                  reason: "Browser runtime is not available.",
                  diagnosticCode: "missing_browser_runtime"))
            },
            canDispatch: { _ in false }
          ))
      }
      let context = request.paneContent.browserContext ?? BrowserPaneContext()
      let result = browserRuntimeStore.prepareHandle(
        BrowserRuntimeRequest(paneContentID: request.paneContentID, context: context)
      )
      if result.failure != nil {
        Task { @MainActor in
          guard self.canRecordRuntimeFailure() else { return }
          self.recordRuntimeFailure(
            for: request.paneContentID,
            context: context,
            code: "browser_profile_unavailable",
            message: "Browser profile is unavailable."
          )
        }
      }
      let endpoint = BrowserPaneRendererActionEndpoint(
        paneID: request.paneContentID,
        runtimeHandle: result.handle,
        addressFocusRegistry: addressFocusRegistry)
      return AnyView(
        BrowserRuntimePaneBridge(
          request: request,
          runtimeHandle: result.handle,
          dispatch: { endpoint.dispatch($0, using: dispatch) },
          canDispatch: { endpoint.canDispatch($0, using: canDispatch) },
          navigationSnapshot: { [weak self] in
            self?.browserRuntimeStore.handle(for: request.paneContentID)?.navigationSnapshot
          },
          attemptPendingFocus: {
            attemptPendingFocus(request.paneContentID)
          },
          addressFocusRegistry: addressFocusRegistry
        ))
    }
  }

  private func liveBrowserPaneContentIDs() -> Set<PaneContentID> {
    Set(
      workspaceStore.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            pane.kind == .browser ? pane.id : nil
          }
        }
      }
    )
  }

  private func recordRuntimeFailure(
    for paneID: PaneContentID,
    context: BrowserPaneContext,
    code: String,
    message: String
  ) {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind == .browser })
    else {
      return
    }
    var failedContext = context
    failedContext.lastError = BrowserPaneError(code: code, message: message)
    var updatedPane = pane
    updatedPane.browserContext = failedContext
    guard case .replaced = owner.tabStore.replacePaneContent(paneID, with: updatedPane, in: tabID)
    else {
      return
    }
    bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?.updatePaneContent(updatedPane)
    sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "browser.runtime_failure")
  }
}

extension IbudoRuntime {
  func bindBrowserMainWindow(_ window: NSWindow) {
    browserRuntimeCoordinator.bindMainWindow(window)
  }
  func reconcileBrowserRuntimes() {
    browserRuntimeCoordinator.reconcileRuntimes()
  }

  func scheduleBrowserRuntimeReconcile() {
    browserRuntimeCoordinator.scheduleRuntimeReconcile()
  }

  func releaseBrowserRuntime(for paneID: PaneContentID) {
    browserRuntimeCoordinator.releaseRuntime(for: paneID)
  }

  func browserPaneContentRenderer() -> (PaneContentRenderRequest) -> AnyView {
    browserRuntimeCoordinator.paneContentRenderer(
      dispatch: { [weak self] request, focusedWindowID in
        guard let self else {
          return .unavailable(
            ActionUnavailable(
              reason: "Browser runtime is not available.",
              diagnosticCode: "missing_browser_runtime"))
        }
        guard self.workspaceServices.isLocal else {
          return .unavailable(ForwardedWorkspaceGraph.offlineAction)
        }
        let context = currentActionContext(focusedWindowID: focusedWindowID)
        return CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
          request,
          context: context,
          runtime: commandRoutingRuntime,
          source: "browser_pane",
          tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder),
          postDispatchObserver: postDispatchObserver
        )
      },
      canDispatch: { [weak self] request, focusedWindowID in
        guard let self, self.workspaceServices.isLocal else { return false }
        return actionDispatcher.canDispatch(
          request,
          context: currentActionContext(focusedWindowID: focusedWindowID))
      },
      attemptPendingFocus: { [weak self] paneID in
        self?.attemptPendingBrowserWebViewFocus(for: paneID)
      }
    )
  }

}
