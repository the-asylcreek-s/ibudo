import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
struct BrowserOpenURLRuntimeActions {
  var workspaceStore: WorkspaceStore
  var surfaceForTab: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  var runtimeStore: BrowserRuntimeStore
  var externalOpener: (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  var searchEngine: BrowserSearchEngine
  var focusPane: (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void
  var scheduleReconcile: () -> Void
  var scheduleSessionPersistence: (String) -> Void

  func openURL(
    _ request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    let profileID = request.profileID ?? .default
    guard let rawURL = request.rawURL else {
      return openEmptyBrowserPane(profileID: profileID, request: request, context: context)
    }

    let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    let policyResult = BrowserNavigationInputResolver.resolve(
      trimmedURL,
      searchEngine: searchEngine,
      isEmptyNewPane: trimmedURL == "about:blank"
    )

    switch policyResult {
    case .embeddedLoad(let url, _):
      return openEmbeddedURL(url, profileID: profileID, request: request, context: context)
    case .emptyNewPane:
      guard let url = URL(string: "about:blank") else {
        return failed(request.actionID, "Browser URL is invalid.", "invalid_browser_url")
      }
      return openEmbeddedURL(url, profileID: profileID, request: request, context: context)
    case .externalHandoff(let url, _):
      return openExternalURL(url, actionID: request.actionID)
    case .denied(let reason):
      return failed(
        request.actionID,
        Self.deniedMessage(for: reason),
        "browser_url_\(reason.rawValue)"
      )
    }
  }

  func navigate(
    _ navigation: BrowserPaneNavigationRequest,
    paneContentID: PaneContentID
  ) {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneContentID),
      let tabID = owner.workspaceTabID,
      let pane = browserPane(paneContentID, in: owner.tabStore, tabID: tabID)
    else {
      return
    }

    switch navigation {
    case .load(let url), .emptyNewPane(let url):
      updateBrowserPane(
        pane,
        in: owner.tabStore,
        tabID: tabID,
        context: BrowserPaneContext(
          currentURL: url, profileID: pane.browserContext?.profileID ?? .default),
        persistenceReason: "browser.navigate"
      )
      runtimeStore.handle(for: paneContentID)?.navigate(to: url)
      scheduleReconcile()
    case .externalHandoff(let url):
      let request = BrowserExternalOpenRequest(url: url, disposition: .externalScheme)
      guard externalOpener(request) == .accepted else {
        var failedContext = pane.browserContext ?? BrowserPaneContext()
        failedContext.lastError = BrowserPaneError(
          code: "browser_external_open_failed",
          message: "Browser URL could not be opened externally."
        )
        updateBrowserPane(
          pane,
          in: owner.tabStore,
          tabID: tabID,
          context: failedContext,
          persistenceReason: "browser.external_open_failed"
        )
        return
      }
    }
  }

  private func openEmbeddedURL(
    _ url: URL,
    profileID: BrowserProfileID,
    request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    let browserContext = BrowserPaneContext(currentURL: url, profileID: profileID)

    if let paneID = request.paneID {
      return navigateTargetPane(
        paneID,
        context: browserContext,
        request: request,
        actionContext: context
      )
    }

    guard let targetTab = targetTab(for: request, context: context) else {
      return .unavailable(Self.missingWorkspaceTab())
    }

    let result: WorkspaceTabBrowserCreateResult
    if let surface = surfaceForTab(targetTab.id),
      let paneContent = targetTab.store.reserveBrowserPaneContent(
        context: browserContext,
        in: targetTab.id
      )
    {
      switch surface.performAppendPaneContent(paneContent) {
      case .succeeded:
        result = .created(paneContent.id)
      case .unavailable(let reason), .rejected(let reason):
        result = .layoutRejected(reason)
      }
    } else {
      result = targetTab.store.createBrowserPane(context: browserContext, in: targetTab.id)
    }

    return handleCreateResult(
      result,
      actionID: request.actionID,
      tabID: targetTab.id,
      context: context
    )
  }

  private func openEmptyBrowserPane(
    profileID: BrowserProfileID,
    request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    let browserContext = BrowserPaneContext(profileID: profileID)

    if let paneID = request.paneID {
      return focusTargetPane(
        paneID,
        request: request,
        actionContext: context
      )
    }

    guard let targetTab = targetTab(for: request, context: context) else {
      return .unavailable(Self.missingWorkspaceTab())
    }

    let result: WorkspaceTabBrowserCreateResult
    if let surface = surfaceForTab(targetTab.id),
      let paneContent = targetTab.store.reserveBrowserPaneContent(
        context: browserContext,
        in: targetTab.id
      )
    {
      switch surface.performAppendPaneContent(paneContent) {
      case .succeeded:
        result = .created(paneContent.id)
      case .unavailable(let reason), .rejected(let reason):
        result = .layoutRejected(reason)
      }
    } else {
      result = targetTab.store.createBrowserPane(context: browserContext, in: targetTab.id)
    }

    return handleCreateResult(
      result,
      actionID: request.actionID,
      tabID: targetTab.id,
      context: context
    )
  }

  private func focusTargetPane(
    _ paneID: PaneContentID,
    request: BrowserOpenURLActionRequest,
    actionContext: ActionContextSnapshot
  ) -> BrowserActionResult {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let ownerTabID = owner.workspaceTabID
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is no longer available.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    if let requestedTabID = request.workspaceTabID, requestedTabID != ownerTabID {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is not in the requested workspace tab.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    guard let pane = pane(ownerPaneID: paneID, in: owner.tabStore, tabID: ownerTabID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is no longer available.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    guard pane.kind == .browser else {
      return failed(
        request.actionID,
        "Target pane is not a browser pane.",
        "browser_target_not_browser"
      )
    }

    _ = owner.tabStore.focusPaneContent(paneID, in: ownerTabID)
    return handleCreateResult(
      .focusedExisting(paneID),
      actionID: request.actionID,
      tabID: ownerTabID,
      context: actionContext
    )
  }

  private func navigateTargetPane(
    _ paneID: PaneContentID,
    context browserContext: BrowserPaneContext,
    request: BrowserOpenURLActionRequest,
    actionContext: ActionContextSnapshot
  ) -> BrowserActionResult {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let ownerTabID = owner.workspaceTabID
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is no longer available.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    if let requestedTabID = request.workspaceTabID, requestedTabID != ownerTabID {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is not in the requested workspace tab.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    guard let pane = pane(ownerPaneID: paneID, in: owner.tabStore, tabID: ownerTabID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is no longer available.",
          diagnosticCode: "browser_target_missing"
        ))
    }

    guard pane.kind == .browser else {
      return failed(
        request.actionID,
        "Target pane is not a browser pane.",
        "browser_target_not_browser"
      )
    }

    let result = owner.tabStore.createBrowserPane(
      context: browserContext,
      targeting: paneID,
      in: ownerTabID
    )
    return handleCreateResult(
      result,
      actionID: request.actionID,
      tabID: ownerTabID,
      context: actionContext
    )
  }

  private func handleCreateResult(
    _ result: WorkspaceTabBrowserCreateResult,
    actionID: ActionID,
    tabID: WorkspaceTabID,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    switch result {
    case .created(let paneID), .focusedExisting(let paneID):
      if let pane = browserPane(paneID, in: workspaceStore.selectedTabStore, tabID: tabID)
        ?? workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id == paneID && $0.kind == .browser })
      {
        surfaceForTab(tabID)?.updatePaneContent(pane)
        if let url = pane.browserContext?.currentURL {
          runtimeStore.handle(for: paneID)?.navigate(to: url)
        }
      }
      focusPane(paneID, tabID, context)
      scheduleReconcile()
      scheduleSessionPersistence("browser.open_url")
      return .succeeded
    case .tabNotFound:
      return .unavailable(Self.missingWorkspaceTab())
    case .invalidContext:
      return failed(actionID, "Browser URL is invalid.", "invalid_browser_context")
    case .layoutRejected(let reason):
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane layout was rejected.",
          diagnosticCode: reason
        ))
    }
  }

  private func openExternalURL(_ url: URL, actionID: ActionID) -> BrowserActionResult {
    let request = BrowserExternalOpenRequest(url: url, disposition: .externalScheme)
    guard externalOpener(request) == .accepted else {
      return failed(
        actionID,
        "Browser URL could not be opened externally.",
        "browser_external_open_failed"
      )
    }
    return .succeeded
  }

  private func updateBrowserPane(
    _ pane: PaneContentRecord,
    in store: WorkspaceTabStore,
    tabID: WorkspaceTabID,
    context: BrowserPaneContext,
    persistenceReason: String
  ) {
    var updatedPane = pane
    updatedPane.browserContext = context
    guard case .replaced = store.replacePaneContent(pane.id, with: updatedPane, in: tabID) else {
      return
    }
    surfaceForTab(tabID)?.updatePaneContent(updatedPane)
    scheduleSessionPersistence(persistenceReason)
  }

  private func targetTab(
    for request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) -> (id: WorkspaceTabID, store: WorkspaceTabStore)? {
    let targetTabID =
      request.workspaceTabID ?? context.workspaceTab?.id
      ?? workspaceStore.selectedTabStore.selectedTabID
    guard let owner = workspaceStore.workspace(containingTabID: targetTabID) else {
      return nil
    }
    return (targetTabID, owner.tabStore)
  }

  private func pane(
    ownerPaneID paneID: PaneContentID,
    in store: WorkspaceTabStore,
    tabID: WorkspaceTabID
  ) -> PaneContentRecord? {
    store.tabs.first(where: { $0.id == tabID })?
      .paneContents.first(where: { $0.id == paneID })
  }

  private func browserPane(
    _ paneID: PaneContentID,
    in store: WorkspaceTabStore,
    tabID: WorkspaceTabID
  ) -> PaneContentRecord? {
    pane(ownerPaneID: paneID, in: store, tabID: tabID).flatMap {
      $0.kind == .browser ? $0 : nil
    }
  }

  private func failed(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> BrowserActionResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .browser,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }

  private static func missingWorkspaceTab() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace tab is no longer available.",
      diagnosticCode: "missing_workspace_tab"
    )
  }

  private static func deniedMessage(for reason: BrowserURLDenialReason) -> String {
    switch reason {
    case .empty:
      return "Browser URL is empty."
    case .searchTerm:
      return "Search is unavailable."
    case .searchQueryTooLong:
      return "Search query is too long."
    case .searchUnavailable:
      return "Search is unavailable."
    case .relativePath:
      return "Local paths are not supported."
    case .localFile:
      return "Local file URLs are not supported."
    case .unsafeScheme:
      return "This URL scheme is blocked."
    case .internalScheme:
      return "Internal Ibudo URLs are blocked."
    case .unsupportedScheme:
      return "This URL scheme is not supported."
    case .malformed:
      return "Browser URL is invalid."
    case .aboutBlankRequiresEmptyPane:
      return "about:blank is only available as an empty browser pane."
    }
  }
}
