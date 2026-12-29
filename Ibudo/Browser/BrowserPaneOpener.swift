import Foundation
import IbudoCore
import IbudoServices

/// Opens a browser pane by asking the server for it. The owner Mac and a viewer take the same path:
/// the server creates the pane, and this Mac waits for it to arrive on the session stream, then
/// takes focus. Only the Mac that asked focuses. The page itself then loads on this Mac alone.
@MainActor
struct BrowserPaneOpener {
  typealias Sender =
    @MainActor (WorkspaceTabID, PaneContentID, URL?, BrowserProfileID, PaneContentID?) async throws
    -> String

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  /// The pane to open next to when the caller names none.
  let firstPane: @MainActor (WorkspaceTabID) -> PaneContentID?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  /// Called at the open. The guard it returns is asked after the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  let focus: @MainActor (PaneContentID, WorkspaceTabID) -> Void
  let layoutChanges: LayoutChangeSignal
  var failed: @MainActor (PaneContentID, String) -> Void = TerminalLinkOpener.logFailure
  var paneWait: Duration = .seconds(3)

  private struct Request {
    let tabID: WorkspaceTabID
    let source: PaneContentID
    let url: URL?
    let profileID: BrowserProfileID
    let sshPaneID: PaneContentID?
    let send: Sender
    let mayFocus: TerminalLinkOpener.FocusGuard
  }

  /// Returns when the pane is open. Nil is success; otherwise the reason it was refused.
  func open(
    url: URL?, profileID: BrowserProfileID, in tabID: WorkspaceTabID, from source: PaneContentID?,
    sshPaneID: PaneContentID? = nil
  ) async -> String? {
    switch request(url, profileID, tabID, source, sshPaneID) {
    case .failure(let refusal): return refusal.code
    case .success(let request): return await run(request)
    }
  }

  /// For callers that cannot wait: what can be checked at once is returned, and the open goes on in
  /// the background. A refusal that comes later is reported.
  func start(
    url: URL?, profileID: BrowserProfileID, in tabID: WorkspaceTabID, from source: PaneContentID?,
    sshPaneID: PaneContentID? = nil
  ) -> String? {
    switch request(url, profileID, tabID, source, sshPaneID) {
    case .failure(let refusal):
      return refusal.code
    case .success(let request):
      Task { @MainActor in
        if let code = await run(request) {
          failed(request.source, code)
          GestureFailurePresenter.report(code)
        }
      }
      return nil
    }
  }

  private struct Refusal: Error { let code: String }

  private func request(
    _ url: URL?, _ profileID: BrowserProfileID, _ tabID: WorkspaceTabID, _ source: PaneContentID?,
    _ sshPaneID: PaneContentID?
  ) -> Result<Request, Refusal> {
    guard let source = source ?? firstPane(tabID) else {
      return .failure(Refusal(code: "missing_workspace_tab"))
    }
    guard let send = sender() else { return .failure(Refusal(code: "session_unavailable")) }
    return .success(
      Request(
        tabID: tabID, source: source, url: url, profileID: profileID, sshPaneID: sshPaneID,
        send: send, mayFocus: focusGuard(tabID)))
  }

  private func run(_ request: Request) async -> String? {
    let created: String
    do {
      created = try await request.send(
        request.tabID, request.source, request.url, request.profileID, request.sshPaneID)
    } catch {
      return TerminalLinkOpener.reason(error)
    }
    let pane = PaneContentID(created)
    guard
      await layoutChanges.wait(timeout: paneWait, until: { isPresent(pane, request.tabID) })
    else { return "pane_not_arrived" }
    if request.mayFocus() { focus(pane, request.tabID) }
    return nil
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { tabID, source, url, profileID, sshPaneID in
      try await commands.createBrowserPane(
        tabID: tabID.rawValue, sourcePaneID: source.rawValue, url: url,
        profileID: profileID.rawValue, sshPaneID: sshPaneID?.rawValue)
    }
  }
}

extension IbudoRuntime {
  func browserPaneOpener(forLinkClick: Bool = false) -> BrowserPaneOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return BrowserPaneOpener(
      sender: { [weak self] in BrowserPaneOpener.sender(for: self?.browserSessionCommands) },
      firstPane: { [weak self] tabID in
        self.flatMap { FilePreviewOpener.firstPane(in: $0.workspaceStore, tabID) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in
        (forLinkClick ? self?.terminalRuntimeRegistry.popupFocusGuard : nil)
          ?? self?.terminalLinkFocusGuard(in: tabID) ?? { false }
      },
      focus: { [weak self] paneID, tabID in
        guard let self else { return }
        if forLinkClick, let show = terminalRuntimeRegistry.showFromPopup { return show(paneID) }
        guard let context = actionContext(tabID: tabID) else { return }
        _ = focusPaneKeyboardOwner(paneID, tabID: tabID, context: context, reason: .paneFocusAction)
      },
      layoutChanges: layoutChanges)
  }
}

extension ForwardedWorkspaceGraph {
  func browserPaneOpener(forLinkClick: Bool = false) -> BrowserPaneOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return BrowserPaneOpener(
      sender: { [weak self] in BrowserPaneOpener.sender(for: self?.sessionWriter.sessionCommands) },
      firstPane: { [weak self] tabID in
        self.flatMap { FilePreviewOpener.firstPane(in: $0.workspaceStore, tabID) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in
        (forLinkClick ? self?.terminalRuntimeRegistry.popupFocusGuard : nil)
          ?? self?.terminalLinkFocusGuard(in: tabID) ?? { false }
      },
      focus: { [weak self] paneID, tabID in
        guard let self else { return }
        if forLinkClick, let show = terminalRuntimeRegistry.showFromPopup { return show(paneID) }
        _ = claimFocus(paneID, in: tabID)
      },
      layoutChanges: layoutChanges)
  }
}
