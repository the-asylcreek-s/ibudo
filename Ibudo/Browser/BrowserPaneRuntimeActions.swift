import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
struct BrowserPaneRuntimeActions {
  private enum Resolution {
    case target(Target)
    case unavailable(ActionUnavailable)
  }

  private struct Target {
    let owner: WorkspaceRuntimeOwner
    let tab: WorkspaceTabRecord
    let pane: PaneContentRecord
    let handle: BrowserRuntimeHandle?
  }

  private let workspaceStore: WorkspaceStore
  private let runtimeStore: BrowserRuntimeStore
  private let copyToPasteboard: @Sendable (String) -> Bool
  private let externalOpener: (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  private let surfaceForTab: (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  private let focusPane:
    (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> ActionDispatchResult
  private let webViewMatchesWindow: (BrowserRuntimeHandle, String?) -> Bool
  private let addressFocusRegistry: BrowserAddressFieldFocusRegistry

  init(
    workspaceStore: WorkspaceStore,
    runtimeStore: BrowserRuntimeStore,
    copyToPasteboard: @escaping @Sendable (String) -> Bool,
    externalOpener: @escaping (BrowserExternalOpenRequest) -> BrowserExternalOpenResult,
    surfaceForTab: @escaping (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    focusPane:
      @escaping (
        PaneContentID, WorkspaceTabID, ActionContextSnapshot
      ) -> ActionDispatchResult,
    webViewMatchesWindow: @escaping (BrowserRuntimeHandle, String?) -> Bool,
    addressFocusRegistry: BrowserAddressFieldFocusRegistry
  ) {
    self.workspaceStore = workspaceStore
    self.runtimeStore = runtimeStore
    self.copyToPasteboard = copyToPasteboard
    self.externalOpener = externalOpener
    self.surfaceForTab = surfaceForTab
    self.focusPane = focusPane
    self.webViewMatchesWindow = webViewMatchesWindow
    self.addressFocusRegistry = addressFocusRegistry
  }

  func availability(
    _ request: BrowserPaneActionRequest,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    switch resolve(request, context: context) {
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .target(let target):
      return capabilityUnavailable(request.actionID, target: target, context: context).map {
        .unavailable($0)
      } ?? .available
    }
  }

  func perform(
    _ request: BrowserPaneActionRequest,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    switch resolve(request, context: context) {
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .target(let target):
      switch request.actionID {
      case "browser.back":
        return performCapability(request.actionID, target: target) { $0.goBack() }
      case "browser.forward":
        return performCapability(request.actionID, target: target) { $0.goForward() }
      case "browser.reload":
        return performCapability(request.actionID, target: target) { $0.reload() }
      case "browser.copy_url":
        return copyURL(request.actionID, target: target)
      case "browser.open_externally":
        return openExternally(request.actionID, target: target)
      case "browser.focus_webview":
        return focusWebView(request.actionID, target: target, context: context)
      case "browser.focus_address_bar":
        return focusAddressBar(request.actionID, target: target, context: context)
      default:
        return .unavailable(Self.unavailable("missing_browser_runtime"))
      }
    }
  }

  private func resolve(
    _ request: BrowserPaneActionRequest,
    context: ActionContextSnapshot
  ) -> Resolution {
    let identity: (WorkspaceTabID, PaneContentID)
    if request.workspaceTabID != nil || request.paneID != nil {
      guard let tabID = request.workspaceTabID, let paneID = request.paneID else {
        return .unavailable(Self.unavailable("browser_target_missing"))
      }
      identity = (tabID, paneID)
    } else {
      guard
        let tabID = context.workspaceTab?.id,
        // The palette can open with the address bar or no field focused; it still targets the selected
        // browser pane. Shortcuts never reach here unfocused: the router drops BrowserPane bindings.
        let pane = context.keyboardOwnerPane ?? context.selectedOrCurrentPane
      else {
        return .unavailable(Self.unavailable("browser_target_missing"))
      }
      guard pane.kind == .browser else {
        return .unavailable(Self.unavailable("browser_target_not_browser"))
      }
      identity = (tabID, pane.id)
    }

    guard let owner = workspaceStore.workspace(containingPaneContentID: identity.1) else {
      return .unavailable(Self.unavailable("browser_target_missing"))
    }
    guard owner.workspaceTabID == identity.0 else {
      return .unavailable(Self.unavailable("browser_target_tab_mismatch"))
    }
    guard
      let tab = owner.tabStore.tabs.first(where: { $0.id == identity.0 }),
      let pane = tab.paneContents.first(where: { $0.id == identity.1 })
    else {
      return .unavailable(Self.unavailable("browser_target_missing"))
    }
    guard pane.kind == .browser else {
      return .unavailable(Self.unavailable("browser_target_not_browser"))
    }
    return .target(
      Target(owner: owner, tab: tab, pane: pane, handle: runtimeStore.handle(for: pane.id)))
  }

  private func capabilityUnavailable(
    _ actionID: ActionID,
    target: Target,
    context: ActionContextSnapshot? = nil
  ) -> ActionUnavailable? {
    if actionID == "browser.copy_url" || actionID == "browser.open_externally" {
      guard let url = target.pane.browserContext?.currentURL else {
        return Self.unavailable("browser_current_url_missing")
      }
      if actionID == "browser.open_externally", !Self.isHTTPURL(url) {
        return Self.unavailable("browser_current_url_unsupported")
      }
      return nil
    }
    if actionID == "browser.focus_address_bar" {
      switch addressFocusRegistry.status(
        for: target.pane.id, intendedWindowID: context?.focusedWindowID
      ) {
      case .installed: return nil
      case .missing: return Self.unavailable("browser_address_focus_missing")
      case .stale: return Self.unavailable("browser_address_focus_stale")
      }
    }
    guard let handle = target.handle else {
      return Self.unavailable("missing_browser_runtime")
    }
    if actionID == "browser.focus_webview" {
      return webViewMatchesWindow(handle, context?.focusedWindowID)
        ? nil
        : Self.unavailable("browser_webview_focus_rejected")
    }
    let available: Bool
    switch actionID {
    case "browser.back":
      available = handle.canGoBack
    case "browser.forward":
      available = handle.canGoForward
    case "browser.reload":
      available = handle.canReload
    default:
      return Self.unavailable("missing_browser_runtime")
    }
    return available ? nil : Self.unavailable(Self.capabilityCode(for: actionID))
  }

  private func performCapability(
    _ actionID: ActionID,
    target: Target,
    operation: (BrowserRuntimeHandle) -> Bool
  ) -> BrowserActionResult {
    guard let handle = target.handle else {
      return .unavailable(Self.unavailable("missing_browser_runtime"))
    }
    return operation(handle)
      ? .succeeded
      : .unavailable(
        capabilityUnavailable(actionID, target: target)
          ?? Self.unavailable(Self.capabilityCode(for: actionID)))
  }

  private func copyURL(_ actionID: ActionID, target: Target) -> BrowserActionResult {
    guard let url = target.pane.browserContext?.currentURL else {
      return .unavailable(Self.unavailable("browser_current_url_missing"))
    }
    guard copyToPasteboard(url.absoluteString) else {
      return .failed(
        Self.failure(
          actionID, "Browser URL could not be copied.",
          "browser_pasteboard_write_failed"))
    }
    return .succeeded
  }

  private func openExternally(_ actionID: ActionID, target: Target) -> BrowserActionResult {
    guard let url = target.pane.browserContext?.currentURL else {
      return .unavailable(Self.unavailable("browser_current_url_missing"))
    }
    guard Self.isHTTPURL(url) else {
      return .unavailable(Self.unavailable("browser_current_url_unsupported"))
    }
    let request = BrowserExternalOpenRequest(
      url: url,
      source: .browserPane(target.pane.id),
      disposition: .systemBrowser
    )
    let result = externalOpener(request)
    guard result == .accepted else {
      target.handle?.synchronizeTransientError(
        BrowserPaneError(
          code: "browser_external_open_failed",
          message: "Browser URL could not be opened externally."))
      replaceVisibleError(
        target: target,
        code: "browser_external_open_failed",
        message: "Browser URL could not be opened externally."
      )
      return .failed(
        Self.failure(
          actionID, "Browser URL could not be opened externally.",
          "browser_external_open_failed"))
    }
    return .succeeded
  }

  private func focusWebView(
    _ actionID: ActionID,
    target: Target,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    guard let handle = target.handle else {
      return .unavailable(Self.unavailable("missing_browser_runtime"))
    }
    guard webViewMatchesWindow(handle, context.focusedWindowID) else {
      return .unavailable(Self.unavailable("browser_webview_focus_rejected"))
    }
    switch focusPane(target.pane.id, target.tab.id, context) {
    case .succeeded: break
    case .unavailable(let unavailable): return .unavailable(unavailable)
    case .failed(let failure): return .failed(failure)
    case .requiresConfirmation:
      return .failed(
        Self.failure(
          actionID, "Browser WebView could not be focused.",
          "browser_webview_focus_rejected"))
    }
    guard webViewMatchesWindow(handle, context.focusedWindowID),
      handle.webView.focus() == .focused,
      webViewMatchesWindow(handle, context.focusedWindowID)
    else {
      return .failed(
        Self.failure(
          actionID, "Browser WebView could not be focused.",
          "browser_webview_focus_rejected"))
    }
    return .succeeded
  }

  private func focusAddressBar(
    _ actionID: ActionID,
    target: Target,
    context: ActionContextSnapshot
  ) -> BrowserActionResult {
    switch addressFocusRegistry.status(
      for: target.pane.id, intendedWindowID: context.focusedWindowID
    ) {
    case .installed: break
    case .missing: return .unavailable(Self.unavailable("browser_address_focus_missing"))
    case .stale: return .unavailable(Self.unavailable("browser_address_focus_stale"))
    }
    switch focusPane(target.pane.id, target.tab.id, context) {
    case .succeeded: break
    case .unavailable(let unavailable): return .unavailable(unavailable)
    case .failed(let failure): return .failed(failure)
    case .requiresConfirmation:
      return .failed(
        Self.failure(
          actionID, "Browser address bar could not be focused.",
          "browser_address_focus_rejected"))
    }
    switch addressFocusRegistry.focus(
      paneID: target.pane.id,
      intendedWindowID: context.focusedWindowID
    ) {
    case .focused: return .succeeded
    case .missing:
      return .unavailable(Self.unavailable("browser_address_focus_missing"))
    case .stale:
      return .unavailable(Self.unavailable("browser_address_focus_stale"))
    case .rejected:
      return .failed(
        Self.failure(
          actionID, "Browser address bar could not be focused.",
          "browser_address_focus_rejected"))
    }
  }

  private func replaceVisibleError(target: Target, code: String, message: String) {
    var updatedPane = target.pane
    var browserContext = target.pane.browserContext ?? BrowserPaneContext()
    browserContext.lastError = BrowserPaneError(code: code, message: message)
    updatedPane.browserContext = browserContext
    guard
      case .replaced = target.owner.tabStore.replacePaneContent(
        target.pane.id, with: updatedPane, in: target.tab.id)
    else { return }
    surfaceForTab(target.tab.id)?.updatePaneContent(updatedPane)
  }

  private static func isHTTPURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return scheme == "http" || scheme == "https"
  }

  private static func failure(
    _ actionID: ActionID, _ message: String, _ code: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID, domain: .browser, severity: .error,
        recovery: .needsUserAction, message: message, diagnosticCode: code))
  }

  private static func capabilityCode(for actionID: ActionID) -> String {
    switch actionID {
    case "browser.back": "browser_back_unavailable"
    case "browser.forward": "browser_forward_unavailable"
    case "browser.reload": "browser_reload_unavailable"
    default: "missing_browser_runtime"
    }
  }

  private static func unavailable(_ code: String) -> ActionUnavailable {
    ActionUnavailable(reason: "Browser action is unavailable.", diagnosticCode: code)
  }
}
