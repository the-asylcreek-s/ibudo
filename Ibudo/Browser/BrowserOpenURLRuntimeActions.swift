import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
struct BrowserOpenURLRuntimeActions {
  private enum TargetResolution {
    case target(Target)
    case unavailable(ActionUnavailable)
  }

  private struct Target {
    let owner: WorkspaceRuntimeOwner
    let tabID: WorkspaceTabID
    let pane: PaneContentRecord
  }

  var workspaceStore: WorkspaceStore
  var surfaceForTab: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  var runtimeStore: BrowserRuntimeStore
  var externalOpener: (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  /// Read per action, so a reloaded search-engine setting applies to the next open.
  var searchEngine: @MainActor () -> BrowserSearchEngine
  var focusPane: (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void
  var scheduleReconcile: () -> Void
  /// The server creates the pane; nil when the session stream is not available.
  var paneOpener: () -> BrowserPaneOpener?
  /// Lets a browser pane go of a closed SSH pane, given in that order.
  var unbindSSHPane: (PaneContentID, PaneContentID) -> Void

  private enum Resolution {
    case embedded(URL, BrowserProfileID)
    case external(URL)
    case done(BrowserActionResult)
  }

  private enum Plan {
    case ready(Creation)
    case refused(BrowserActionResult)
  }

  private struct Creation {
    let opener: BrowserPaneOpener
    let url: URL?
    let profileID: BrowserProfileID
    let tabID: WorkspaceTabID
    let source: PaneContentID?
    let sshPaneID: PaneContentID?
  }

  /// For callers that cannot wait, such as a menu: the pane opens in the background.
  func openURL(
    _ request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    switch resolve(request) {
    case .done(let result):
      return result
    case .external(let url):
      return openExternalURL(url, request: request)
    case .embedded(let url, let profileID):
      if let paneID = request.paneID {
        return openInExistingPane(paneID, url, profileID, request, context)
      }
      switch creation(url, profileID, request, context) {
      case .refused(let result):
        return result
      case .ready(let creation):
        let refusal = creation.opener.start(
          url: creation.url, profileID: profileID, in: creation.tabID, from: creation.source,
          sshPaneID: creation.sshPaneID)
        return result(refusal, request)
      }
    }
  }

  /// Returns when the pane is open, so a refusal reaches the caller.
  func openURLAsync(
    _ request: BrowserOpenURLActionRequest,
    context: ActionContextSnapshot
  ) async -> BrowserActionResult {
    guard request.paneID == nil, case .embedded(let url, let profileID) = resolve(request) else {
      return openURL(request, context: context)
    }
    switch creation(url, profileID, request, context) {
    case .refused(let result):
      return result
    case .ready(let creation):
      let refusal = await creation.opener.open(
        url: creation.url, profileID: profileID, in: creation.tabID, from: creation.source,
        sshPaneID: creation.sshPaneID)
      return result(refusal, request)
    }
  }

  private func resolve(_ request: BrowserOpenURLActionRequest) -> Resolution {
    let profileID = request.profileID ?? .default
    guard let rawURL = request.rawURL else {
      return .embedded(Self.emptyPage, profileID)
    }
    let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    switch BrowserNavigationInputResolver.resolve(
      trimmedURL,
      searchEngine: searchEngine(),
      isEmptyNewPane: trimmedURL == "about:blank"
    ) {
    case .embeddedLoad(let url, _):
      return .embedded(url, profileID)
    case .emptyNewPane:
      return .embedded(Self.emptyPage, profileID)
    case .externalHandoff(let url, _):
      return .external(url)
    case .denied(let reason):
      return .done(
        failed(request.actionID, Self.deniedMessage(for: reason), "browser_url_\(reason.rawValue)"))
    }
  }

  private static let emptyPage = URL(string: "about:blank")!

  private func openInExistingPane(
    _ paneID: PaneContentID,
    _ url: URL,
    _ profileID: BrowserProfileID,
    _ request: BrowserOpenURLActionRequest,
    _ context: ActionContextSnapshot
  ) -> BrowserActionResult {
    guard request.rawURL != nil else {
      return focusTargetPane(paneID, request: request, actionContext: context)
    }
    return navigateTargetPane(
      paneID, context: BrowserPaneContext(currentURL: url, profileID: profileID),
      request: request, actionContext: context)
  }

  private func creation(
    _ url: URL,
    _ profileID: BrowserProfileID,
    _ request: BrowserOpenURLActionRequest,
    _ context: ActionContextSnapshot
  ) -> Plan {
    guard let targetTab = targetTab(for: request, context: context) else {
      return .refused(.unavailable(Self.missingWorkspaceTab()))
    }
    guard let opener = paneOpener() else {
      return .refused(Self.unavailableOpen("session_unavailable"))
    }
    let targetURL = url == Self.emptyPage ? nil : url
    let source = context.workspaceTab?.id == targetTab.id ? context.selectedPane?.id : nil
    let sshPaneID: PaneContentID? =
      if let targetURL, BrowserURLPolicy.isLoopbackWebURL(targetURL), let source,
        pane(ownerPaneID: source, in: targetTab.store, tabID: targetTab.id)?.kind == .sshTerminal
      {
        source
      } else {
        nil
      }
    return .ready(
      Creation(
        opener: opener, url: targetURL, profileID: profileID, tabID: targetTab.id, source: source,
        sshPaneID: sshPaneID))
  }

  private func result(_ refusal: String?, _ request: BrowserOpenURLActionRequest) -> BrowserActionResult {
    switch refusal {
    case nil:
      return .succeeded
    case "missing_workspace_tab":
      return .unavailable(Self.missingWorkspaceTab())
    case "session_unavailable":
      return Self.unavailableOpen("session_unavailable")
    case "invalid_url":
      return failed(request.actionID, "Browser URL is invalid.", "browser_url_malformed")
    case let code?:
      return failed(request.actionID, "The browser pane could not be opened.", code)
    }
  }

  private static func unavailableOpen(_ code: String) -> BrowserActionResult {
    .unavailable(
      ActionUnavailable(reason: "The browser pane could not be opened.", diagnosticCode: code))
  }

  private func focusTargetPane(
    _ paneID: PaneContentID,
    request: BrowserOpenURLActionRequest,
    actionContext: ActionContextSnapshot
  ) -> BrowserActionResult {
    let target: Target
    switch resolveTarget(paneID, requestedTabID: request.workspaceTabID) {
    case .target(let resolvedTarget):
      target = resolvedTarget
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    }

    _ = target.owner.tabStore.focusPaneContent(paneID, in: target.tabID)
    guard let pane = browserPane(paneID, in: target.owner.tabStore, tabID: target.tabID) else {
      return .unavailable(Self.missingWorkspaceTab())
    }
    surfaceForTab(target.tabID)?.updatePaneContent(pane)
    if let url = pane.browserContext?.currentURL {
      if let handle = runtimeStore.handle(for: paneID) {
        handle.navigate(to: url)
      } else if runtimeStore.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: pane.browserContext ?? BrowserPaneContext())
      ).handle == nil {
        return .unavailable(
          ActionUnavailable(
            reason: "Browser runtime is not available.",
            diagnosticCode: "missing_browser_runtime"))
      }
    }
    focusPane(paneID, target.tabID, actionContext)
    scheduleReconcile()
    return .succeeded
  }

  private func navigateTargetPane(
    _ paneID: PaneContentID,
    context requestedBrowserContext: BrowserPaneContext,
    request: BrowserOpenURLActionRequest,
    actionContext: ActionContextSnapshot
  ) -> BrowserActionResult {
    let target: Target
    switch resolveTarget(paneID, requestedTabID: request.workspaceTabID) {
    case .target(let resolvedTarget):
      target = resolvedTarget
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    }

    guard let currentContext = target.pane.browserContext else {
      return failed(request.actionID, "Browser pane context is invalid.", "invalid_browser_context")
    }
    // The profile is fixed when the server creates the pane.
    if let profileID = request.profileID, profileID != currentContext.profileID {
      return failed(
        request.actionID, "A browser pane keeps its profile.", "browser_profile_immutable")
    }
    var browserContext = requestedBrowserContext
    browserContext.profileID = currentContext.profileID
    browserContext.sshPaneID = currentContext.sshPaneID
    // A new address leaves a closed SSH pane behind. The same one is a retry and keeps it, so it
    // never opens this Mac's own port.
    if let sshPaneID = currentContext.sshPaneID,
      workspaceStore.workspace(containingPaneContentID: sshPaneID) == nil,
      Self.withRootPath(browserContext.currentURL) != Self.withRootPath(currentContext.currentURL)
    {
      browserContext.sshPaneID = nil
      unbindSSHPane(paneID, sshPaneID)
    }

    var existingHandle = runtimeStore.handle(for: paneID)
    // A web view keeps the SSH pane it was made for.
    if let handle = existingHandle, handle.sshPaneID != browserContext.sshPaneID {
      runtimeStore.releaseHandle(for: paneID)
      existingHandle = nil
    }
    var preparedHandle: BrowserRuntimeHandle?
    if existingHandle == nil, browserContext.currentURL != nil {
      let preparation = runtimeStore.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: browserContext))
      guard let handle = preparation.handle else {
        return .unavailable(
          ActionUnavailable(
            reason: "Browser profile is not available.",
            diagnosticCode: "browser_profile_unavailable"))
      }
      // The first page this pane loads is the one the user typed: the server hears of it.
      handle.forgetReportedURL()
      // The context written below would otherwise clear the load's own error.
      browserContext.lastError = handle.lastError
      preparedHandle = handle
    }

    let result = target.owner.tabStore.focusExistingBrowserPane(
      paneID,
      updatingContext: browserContext,
      in: target.tabID
    )
    guard case .focusedExisting = result else {
      if preparedHandle != nil {
        runtimeStore.releaseHandle(for: paneID)
      }
      switch result {
      case .tabNotFound:
        return .unavailable(Self.missingWorkspaceTab())
      case .created, .focusedExisting, .invalidContext:
        return failed(request.actionID, "Browser URL is invalid.", "invalid_browser_context")
      case .layoutRejected(let reason):
        return .unavailable(
          ActionUnavailable(
            reason: "Browser pane layout was rejected.",
            diagnosticCode: reason))
      }
    }

    guard let updatedPane = browserPane(paneID, in: target.owner.tabStore, tabID: target.tabID)
    else {
      if preparedHandle != nil {
        runtimeStore.releaseHandle(for: paneID)
      }
      return .unavailable(Self.missingWorkspaceTab())
    }
    surfaceForTab(target.tabID)?.updatePaneContent(updatedPane)
    if let url = updatedPane.browserContext?.currentURL, let existingHandle {
      existingHandle.navigate(to: url)
    }
    focusPane(paneID, target.tabID, actionContext)
    scheduleReconcile()
    return .succeeded
  }

  private static func withRootPath(_ url: URL?) -> URL? {
    guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.path.isEmpty
    else { return url }
    parts.path = "/"
    return parts.url
  }

  private func openExternalURL(
    _ url: URL,
    request: BrowserOpenURLActionRequest
  ) -> BrowserActionResult {
    let source: BrowserExternalOpenSource
    if let paneID = request.paneID {
      switch resolveTarget(
        paneID,
        requestedTabID: request.workspaceTabID
      ) {
      case .target:
        source = .browserPane(paneID)
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      }
    } else {
      source = .action(request.actionID)
    }
    let externalRequest = BrowserExternalOpenRequest(
      url: url,
      source: source,
      disposition: .externalScheme
    )
    guard externalOpener(externalRequest) == .accepted else {
      return failed(
        request.actionID,
        "Browser URL could not be opened externally.",
        "browser_external_open_failed"
      )
    }
    return .succeeded
  }

  private func resolveTarget(
    _ paneID: PaneContentID,
    requestedTabID: WorkspaceTabID?
  ) -> TargetResolution {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let ownerTabID = owner.workspaceTabID,
      let pane = pane(ownerPaneID: paneID, in: owner.tabStore, tabID: ownerTabID)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is no longer available.",
          diagnosticCode: "browser_target_missing"))
    }
    guard requestedTabID == nil || requestedTabID == ownerTabID else {
      return .unavailable(
        ActionUnavailable(
          reason: "Browser pane target is not in the requested workspace tab.",
          diagnosticCode: "browser_target_tab_mismatch"))
    }
    guard pane.kind == .browser else {
      return .unavailable(
        ActionUnavailable(
          reason: "Target pane is not a browser pane.",
          diagnosticCode: "browser_target_not_browser"))
    }
    return .target(Target(owner: owner, tabID: ownerTabID, pane: pane))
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
      return "Internal ibùdó URLs are blocked."
    case .unsupportedScheme:
      return "This URL scheme is not supported."
    case .malformed:
      return "Browser URL is invalid."
    case .aboutBlankRequiresEmptyPane:
      return "about:blank is only available as an empty browser pane."
    }
  }
}
