import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import os

struct TerminalLinkOpenRequest: Equatable, Sendable {
  let tabID: WorkspaceTabID
  let sourcePaneID: PaneContentID
  /// The clicked text as written.
  let text: String
}

/// Opens a path clicked in a terminal: a file as a preview, a folder in the Files panel. The owner
/// Mac and a viewer take the same path. The server checks the path. For a file it creates the pane,
/// and this Mac waits for the pane to arrive on the session stream, then reveals the line and takes
/// focus. For a folder this Mac shows it itself. Each device supplies the parts that differ as
/// closures.
@MainActor
struct TerminalLinkOpener {
  typealias Sender = @MainActor (TerminalLinkOpenRequest) async throws -> LinkOpenResult
  /// Asked after the server replied: does the click still own the focus?
  typealias FocusGuard = @MainActor () -> Bool
  /// Is this click still the latest one?
  typealias LatestCheck = @MainActor () -> Bool

  /// Refusals for text that is no file here, as for a missing path. On the owner they leave the
  /// click to the external opener, as before.
  private static let externalOpenerCodes: Set<String> = ["link_not_a_file", "link_not_found"]
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "TerminalLink")

  let side: LinkTiming.Side
  let pane: @MainActor (PaneContentID) -> (tabID: WorkspaceTabID, kind: PaneKind)?
  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  let previewPath: @MainActor (PaneContentID, WorkspaceTabID) -> String?
  /// Called at the click. The guard it returns is asked after the reply.
  let focusGuard: @MainActor (WorkspaceTabID) -> FocusGuard
  /// Scrolls the preview to the clicked line, whoever holds the keyboard by then.
  let reveal: @MainActor (PaneContentID, Int) -> Void
  let focus: @MainActor (PaneContentID, WorkspaceTabID) -> Void
  /// Called at the click: neither the replies nor the tree's loads end in click order.
  let claimReveal: @MainActor () -> LatestCheck
  /// Shows the folder in the Files panel, whose tree follows the clicked pane. False when it is not
  /// under the tree's root.
  let revealFolder: @MainActor (String, PaneContentID, WorkspaceTabID, LatestCheck) async -> Bool
  /// A viewer must not open a path of the same name on its own disk.
  let fallsBackToExternal: Bool
  /// The pane can arrive in a batch, a replay or a fresh snapshot; each fires this.
  let layoutChanges: LayoutChangeSignal
  var failed: @MainActor (PaneContentID, String) -> Void = Self.logFailure
  var paneWait: Duration = .seconds(3)

  /// False sends the link to the external opener.
  func open(_ text: String, in paneID: PaneContentID) async -> Bool {
    guard let source = pane(paneID), source.kind == .terminal || source.kind == .sshTerminal,
      case .file(let clicked, _, _)? = TerminalLinkTarget(text)
    else { return false }
    let click = LinkTiming.begin(side: side)
    return await LinkTiming.$click.withValue(click) {
      LinkTiming.log("click")
      let handled = await run(text, naming: clicked, in: paneID, source: source, click: click)
      LinkTiming.log("outcome", handled.timing)
      // No preview will load for it, so later preview events must not be counted as its steps.
      if !handled.opened { LinkTiming.forget(click) }
      return handled.result
    }
  }

  private func run(
    _ text: String, naming clicked: String, in paneID: PaneContentID,
    source: (tabID: WorkspaceTabID, kind: PaneKind), click: LinkTiming.Click
  ) async -> (result: Bool, opened: Bool, timing: String) {
    let mayFocus = focusGuard(source.tabID)
    let isLatest = claimReveal()
    guard let send = sender() else {
      failed(paneID, "session_unavailable")
      GestureFailurePresenter.report("session_unavailable")
      return (true, false, "result=unavailable")
    }
    let request = TerminalLinkOpenRequest(tabID: source.tabID, sourcePaneID: paneID, text: text)
    let sent = ContinuousClock.now
    LinkTiming.log("command_sent")
    let opened: LinkOpenResult
    do {
      opened = try await send(request)
    } catch {
      let code = Self.reason(error)
      LinkTiming.log("command_reply", since: sent, "ok=0 code=\(code)")
      if fallsBackToExternal, source.kind == .terminal,
        Self.externalOpenerCodes.contains(code)
      {
        return (false, false, "result=external code=\(code)")
      }
      failed(paneID, code)
      GestureFailurePresenter.report(code, link: clicked)
      return (true, false, "result=refused code=\(code)")
    }
    let previewID: String
    let line: Int?
    switch opened {
    case .folder(let path):
      LinkTiming.log("command_reply", since: sent, "ok=1 folder=1")
      return await showFolder(
        path, from: paneID, in: source.tabID, mayFocus: mayFocus, isLatest: isLatest)
    case .preview(let id, _, let reused, let previewLine):
      (previewID, line) = (id, previewLine)
      LinkTiming.log("command_reply", since: sent, "ok=1 reused=\(reused ? 1 : 0)")
    }
    let replied = ContinuousClock.now

    let preview = PaneContentID(previewID)
    guard
      await layoutChanges.wait(
        timeout: paneWait, until: { isPresent(preview, source.tabID) })
    else {
      failed(paneID, "pane_not_arrived")
      GestureFailurePresenter.report("pane_not_arrived")
      return (true, false, "result=missing")
    }
    if let path = previewPath(preview, source.tabID) { LinkTiming.setPath(path, for: click) }
    LinkTiming.log("pane_in_store", since: replied)
    if let line { reveal(preview, line) }
    guard mayFocus() else { return (true, true, "result=opened focus=0") }
    let claimStarted = ContinuousClock.now
    focus(preview, source.tabID)
    LinkTiming.log("focus_claimed", since: claimStarted)
    return (true, true, "result=opened focus=1")
  }

  private func showFolder(
    _ path: String, from paneID: PaneContentID, in tabID: WorkspaceTabID, mayFocus: FocusGuard,
    isLatest: LatestCheck
  ) async -> (result: Bool, opened: Bool, timing: String) {
    guard mayFocus(), isLatest() else { return (true, false, "result=folder focus=0") }
    focus(paneID, tabID)
    guard await revealFolder(path, paneID, tabID, isLatest) else {
      failed(paneID, "link_folder_outside_root")
      GestureFailurePresenter.report("link_folder_outside_root", link: path)
      return (true, false, "result=refused code=link_folder_outside_root")
    }
    return (true, false, "result=folder focus=1")
  }

  static func reason(_ error: Error) -> String {
    switch error {
    case ServerServiceError.remote(let code, _), ServerServiceError.remoteWithPhase(let code, _, _):
      return code
    case ServerServiceError.timeout: return "timeout"
    case ServerServiceError.disconnected: return "disconnected"
    case ServerServiceError.staleIdentity: return "stale_identity"
    case ServerServiceError.transport: return "disconnected"
    case ServerServiceError.invalidResponse: return "invalid_response"
    case ServerServiceError.unsupported: return "unsupported"
    case ServerServiceError.versionMismatch(let mismatch): return mismatch.rawValue
    case ServerServiceError.requestMismatch: return "request_mismatch"
    case ServerServiceError.tooLarge: return "too_large"
    case is CancellationError: return "cancelled"
    default: return "command_failed"
    }
  }

  /// What a clicked URL opens on this Mac. Nil opens nothing and tells the user why.
  static func openableLink(_ text: String, _ relayed: RelayedURL) -> String? {
    switch relayed {
    case .notNeeded: return text
    case .relayed(let url): return url.absoluteString
    case .failed, .sshPaneClosed:
      GestureFailurePresenter.report(relay: relayed)
      return nil
    }
  }

  static func logFailure(pane _: PaneContentID, reason: String) {
    logger.notice("terminal_link.open_failed code=\(reason, privacy: .public)")
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { request in
      try await commands.openLink(
        tabID: request.tabID.rawValue, sourcePaneID: request.sourcePaneID.rawValue,
        text: request.text)
    }
  }
}

extension TerminalLinkOpener {
  /// Looks panes up in one workspace store: a pane's tab and kind, and a pane's record in a tab.
  @MainActor
  static func store(_ workspaceStore: WorkspaceStore) -> (
    pane: @MainActor (PaneContentID) -> (tabID: WorkspaceTabID, kind: PaneKind)?,
    record: @MainActor (PaneContentID, WorkspaceTabID) -> PaneContentRecord?
  ) {
    (
      pane: { paneID in
        guard let owner = workspaceStore.workspace(containingPaneContentID: paneID),
          let tabID = owner.workspaceTabID,
          let record = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
            .first(where: { $0.id == paneID })
        else { return nil }
        return (tabID, record.kind)
      },
      record: { paneID, tabID in
        workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs
          .first(where: { $0.id == tabID })?.paneContents.first(where: { $0.id == paneID })
      }
    )
  }

  static func previewPath(of record: PaneContentRecord?) -> String? {
    let location = record?.filePreviewContext?.location
    return location?.local?.path ?? location?.remote?.path
  }
}

extension BrowserPaneOpener {
  /// Opens a clicked web link in a browser pane beside its terminal, when the setting asks for that.
  /// False leaves the link to the external opener. The pane gets the link as written: each Mac
  /// rewrites a loopback one only when it loads it.
  func openTerminalLink(
    _ text: String, in paneID: PaneContentID, destination: WebLinkDestination?,
    workspaceStore: WorkspaceStore
  ) -> Bool {
    guard destination == .embeddedBrowser, let url = URL(string: text),
      ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false,
      let source = TerminalLinkOpener.store(workspaceStore).pane(paneID)
    else { return false }
    let onSSHHost = source.kind == .sshTerminal && BrowserURLPolicy.isLoopbackWebURL(url)
    if let code = start(
      url: url, profileID: .default, in: source.tabID, from: paneID,
      sshPaneID: onSSHHost ? paneID : nil)
    {
      failed(paneID, code)
      GestureFailurePresenter.report(code)
    }
    return true
  }
}

extension IbudoRuntime {
  func makeTerminalLinkOpener() -> TerminalLinkOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return TerminalLinkOpener(
      side: .owner, pane: lookup.pane,
      sender: { [weak self] in
        TerminalLinkOpener.sender(
          for: self?.sessionCommandsForTesting
            ?? self?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      previewPath: { paneID, tabID in
        TerminalLinkOpener.previewPath(of: lookup.record(paneID, tabID))
      },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      reveal: { [weak self] paneID, line in
        self?.filePreviewRuntimeStore.requestReveal(line: line, in: paneID)
      },
      focus: { [weak self] paneID, tabID in
        guard let self else { return }
        if let show = terminalRuntimeRegistry.showFromPopup { return show(paneID) }
        guard let context = actionContext(tabID: tabID) else { return }
        _ = focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction,
          scheduleFileWatchReconcile: false)
      },
      claimReveal: { [weak self] in self?.fileTreeRuntimeStore.claimReveal() ?? { false } },
      revealFolder: { [weak self] path, paneID, tabID, isLatest in
        await self?.revealFolderInFiles(path, from: paneID, tabID: tabID, isLatest: isLatest)
          ?? true
      },
      fallsBackToExternal: true, layoutChanges: layoutChanges)
  }

  func bindTerminalLinkOpening() {
    let opener = makeTerminalLinkOpener()
    terminalRuntimeRegistry.bindOpenPathHandler { pane, text in
      await opener.open(text, in: pane)
    }
    terminalRuntimeRegistry.bindOpenURLRewriteHandler { [weak self] pane, text in
      if let self,
        browserPaneOpener().openTerminalLink(
          text, in: pane,
          destination: (settingsConfiguration?.current ?? configuration)?.config.browser
            .terminalLinkDestination,
          workspaceStore: workspaceStore)
      {
        return nil
      }
      return TerminalLinkOpener.openableLink(
        text, self?.relayedTerminalLink(text, in: pane) ?? .failed)
    }
  }

  private func revealFolderInFiles(
    _ path: String, from paneID: PaneContentID, tabID: WorkspaceTabID,
    isLatest: TerminalLinkOpener.LatestCheck
  ) async -> Bool {
    if selectedWorkspaceTabStore.showSidebarMode(.files, for: tabID) {
      let id: ActionID = "workspace_tab.toggle_files_sidebar"
      postDispatchObserver?(ActionRequest(id: id), .succeeded(ActionDispatchReceipt(actionID: id)))
    }
    await reconcileFileTreeRuntimes()
    guard isLatest(), let tab = selectedWorkspaceTabStore.selectedTab, tab.id == tabID,
      tab.focusState.selectedPaneContentID == paneID,
      let tree = fileTreeRuntimeStore.model(for: tabID)
    else { return true }
    return await tree.reveal(path, isLatest: isLatest)
  }

  /// The click keeps the focus while this window shows the tab and the keyboard stays on the pane
  /// it was on. A pane arriving on the stream does not move the keyboard.
  func terminalLinkFocusGuard(in tabID: WorkspaceTabID) -> TerminalLinkOpener.FocusGuard {
    // A click in the popup is followed for as long as the popup keeps the keyboard.
    if terminalRuntimeRegistry.showFromPopup != nil {
      return { [weak self] in self?.terminalRuntimeRegistry.showFromPopup != nil }
    }
    let keyboardOwner = paneKeyboardOwner(in: tabID)
    return { [weak self] in
      guard let self else { return false }
      return remoteServers.activeGraph == nil && selectedWorkspaceTabStore.selectedTab?.id == tabID
        && paneKeyboardOwner(in: tabID) == keyboardOwner
    }
  }
}

extension ForwardedWorkspaceGraph {
  func makeTerminalLinkOpener() -> TerminalLinkOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return TerminalLinkOpener(
      side: .viewer, pane: lookup.pane,
      sender: { [weak self] in TerminalLinkOpener.sender(for: self?.sessionWriter.sessionCommands) },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      previewPath: { paneID, tabID in
        TerminalLinkOpener.previewPath(of: lookup.record(paneID, tabID))
      },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      reveal: { [weak self] paneID, line in
        self?.files.previews.requestReveal(line: line, in: paneID)
      },
      focus: { [weak self] paneID, tabID in
        guard let self else { return }
        if let show = terminalRuntimeRegistry.showFromPopup { return show(paneID) }
        // Every claim ends the focus guard of a later click still waiting for its reply.
        guard !paneHasKeyboardFocus(paneID, in: tabID) else { return }
        _ = claimFocus(paneID, in: tabID)
      },
      claimReveal: { [weak self] in self?.files.tree.store.claimReveal() ?? { false } },
      revealFolder: { [weak self] path, paneID, tabID, isLatest in
        await self?.revealFolderInFiles(path, from: paneID, tabID: tabID, isLatest: isLatest)
          ?? true
      },
      fallsBackToExternal: false, layoutChanges: layoutChanges)
  }

  func bindTerminalLinkOpening() {
    let opener = makeTerminalLinkOpener()
    terminalRuntimeRegistry.bindOpenPathHandler { pane, text in
      await opener.open(text, in: pane)
    }
    terminalRuntimeRegistry.bindOpenURLRewriteHandler { [weak self] pane, text in
      if let self,
        browserPaneOpener().openTerminalLink(
          text, in: pane, destination: browserSettings.terminalLinkDestination,
          workspaceStore: workspaceStore)
      {
        return nil
      }
      return TerminalLinkOpener.openableLink(
        text, self?.relayedTerminalLink(text, in: pane) ?? .failed)
    }
  }

  private func revealFolderInFiles(
    _ path: String, from paneID: PaneContentID, tabID: WorkspaceTabID,
    isLatest: TerminalLinkOpener.LatestCheck
  ) async -> Bool {
    if workspaceStore.selectedTabStore.showSidebarMode(.files, for: tabID) {
      let id = ForwardedFilesRuntime.sidebarAction
      didDispatch(ActionRequest(id: id), result: .succeeded(ActionDispatchReceipt(actionID: id)))
    }
    // The tree's own reconcile loads in a task; this one can be awaited.
    await files.tree.store.reconcileSelectedTab(context: actionContext(), liveTabIDs: [tabID])
    guard isLatest(), let tab = workspaceStore.selectedTabStore.selectedTab, tab.id == tabID,
      tab.focusState.selectedPaneContentID == paneID,
      let tree = files.tree.store.model(for: tabID)
    else { return true }
    return await tree.reveal(path, isLatest: isLatest)
  }

  /// The click keeps the focus while this graph is shown on the same workspace and tab and no
  /// focus claim was made since.
  func terminalLinkFocusGuard(in tabID: WorkspaceTabID) -> TerminalLinkOpener.FocusGuard {
    if terminalRuntimeRegistry.showFromPopup != nil {
      return { [weak self] in self?.terminalRuntimeRegistry.showFromPopup != nil }
    }
    let workspaceID = workspaceStore.selectedWorkspaceID
    let focusRevision = focusRevision
    return { [weak self] in
      guard let self else { return false }
      return isDisplayed && servicesAvailable
        && workspaceStore.selectedWorkspaceID == workspaceID && self.focusRevision == focusRevision
        && workspaceStore.selectedTabStore.selectedTab?.id == tabID
    }
  }
}
