import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import SwiftUI

@MainActor
final class BrowserRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let browserRuntimeStore: BrowserRuntimeStore
  private let browserExternalURLOpener: BrowserExternalURLOpener
  private let searchEngine: BrowserSearchEngine
  private let pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  private let sessionPersistenceCoordinator: SessionPersistenceCoordinator?

  init(
    workspaceStore: WorkspaceStore,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    browserRuntimeStore: BrowserRuntimeStore,
    browserExternalURLOpener: BrowserExternalURLOpener,
    searchEngine: BrowserSearchEngine,
    pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  ) {
    self.workspaceStore = workspaceStore
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.browserRuntimeStore = browserRuntimeStore
    self.browserExternalURLOpener = browserExternalURLOpener
    self.searchEngine = searchEngine
    self.pendingWebViewFocusRequests = pendingWebViewFocusRequests
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
  }

  func hasPendingWebViewFocus(for paneID: PaneContentID) -> Bool {
    pendingWebViewFocusRequests.contains(paneID)
  }

  func attemptPendingWebViewFocus(
    for paneID: PaneContentID,
    isKeyboardFocusedBrowserPane: Bool
  ) -> BrowserWebViewFocusOutcome? {
    guard pendingWebViewFocusRequests.contains(paneID), isKeyboardFocusedBrowserPane else {
      return nil
    }
    guard !browserRuntimeFocusWouldStealBrowserAddressTextInput() else {
      return nil
    }
    guard let handle = browserRuntimeStore.handle(for: paneID) else {
      return nil
    }
    let outcome = handle.webView.focus()
    if outcome == .focused {
      pendingWebViewFocusRequests.remove(paneID)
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
    navigatePane:
      @escaping @MainActor (
        PaneContentID,
        BrowserPaneNavigationRequest
      ) -> Void,
    focusPane: @escaping @MainActor (PaneContentID) -> Void,
    attemptPendingFocus: @escaping @MainActor (PaneContentID) -> BrowserWebViewFocusOutcome?
  ) -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self else {
        return AnyView(
          BrowserRuntimePaneBridge(
            request: request,
            runtimeHandle: nil,
            searchEngine: self?.searchEngine ?? .default,
            navigate: { _ in }
          ))
      }
      let context = request.paneContent.browserContext ?? BrowserPaneContext()
      let result = browserRuntimeStore.prepareHandle(
        BrowserRuntimeRequest(paneContentID: request.paneContentID, context: context)
      )
      if result.failure != nil {
        Task { @MainActor in
          self.recordRuntimeFailure(
            for: request.paneContentID,
            context: context,
            code: "browser_profile_unavailable",
            message: "Browser profile is unavailable."
          )
        }
      }
      return AnyView(
        BrowserRuntimePaneBridge(
          request: request,
          runtimeHandle: result.handle,
          searchEngine: searchEngine,
          navigate: { navigation in
            navigatePane(request.paneContentID, navigation)
          },
          claimPaneFocus: {
            focusPane(request.paneContentID)
          },
          attemptPendingFocus: {
            attemptPendingFocus(request.paneContentID)
          }
        ))
    }
  }

  func navigate(
    _ paneContentID: PaneContentID,
    navigation: BrowserPaneNavigationRequest,
    focusPane:
      @escaping @MainActor (
        PaneContentID,
        WorkspaceTabID,
        ActionContextSnapshot
      ) -> Void
  ) {
    openURLRuntimeActions(focusPane: focusPane).navigate(
      navigation,
      paneContentID: paneContentID
    )
  }

  private func openURLRuntimeActions(
    focusPane:
      @escaping @MainActor (
        PaneContentID,
        WorkspaceTabID,
        ActionContextSnapshot
      ) -> Void
  ) -> BrowserOpenURLRuntimeActions {
    BrowserOpenURLRuntimeActions(
      workspaceStore: workspaceStore,
      surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:),
      runtimeStore: browserRuntimeStore,
      externalOpener: browserExternalURLOpener.open,
      searchEngine: searchEngine,
      focusPane: focusPane,
      scheduleReconcile: { [weak self] in
        self?.scheduleRuntimeReconcile()
      },
      scheduleSessionPersistence: { [weak self] reason in
        self?.sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: reason)
      }
    )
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
      navigatePane: { [weak self] paneID, navigation in
        self?.navigateBrowserPane(paneID, navigation: navigation)
      },
      focusPane: { [weak self] paneID in
        guard let self else {
          return
        }
        _ = focusPaneKeyboardOwner(
          paneID,
          context: currentActionContext(),
          reason: .paneFocusAction
        )
      },
      attemptPendingFocus: { [weak self] paneID in
        self?.attemptPendingBrowserWebViewFocus(for: paneID)
      }
    )
  }

  func navigateBrowserPane(
    _ paneContentID: PaneContentID,
    navigation: BrowserPaneNavigationRequest
  ) {
    browserRuntimeCoordinator.navigate(
      paneContentID,
      navigation: navigation,
      focusPane: { [weak self] paneID, tabID, context in
        guard let self else {
          return
        }
        _ = focusPaneKeyboardOwner(
          paneID,
          tabID: tabID,
          context: context,
          reason: .paneFocusAction
        )
      }
    )
  }
}
