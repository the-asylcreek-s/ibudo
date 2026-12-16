import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import os

struct TerminalLinkOpenRequest: Equatable, Sendable {
  let tabID: WorkspaceTabID
  let sourcePaneID: PaneContentID
  /// The clicked text as written.
  let text: String
  /// The directory this Mac resolved for the pane. Nil leaves it to the server.
  let cwd: String?
}

/// Opens a file path clicked in a terminal as a preview. The owner Mac and a viewer take the same
/// path: the server checks the file and creates the pane, and this Mac waits for the pane to arrive
/// on the session stream, then reveals the line and takes focus. Each device supplies the parts that
/// differ as closures.
@MainActor
struct TerminalLinkOpener {
  typealias Sender = @MainActor (TerminalLinkOpenRequest) async throws -> LinkOpenResult
  /// Asked once the pane is here: does the click still own the focus?
  typealias FocusGuard = @MainActor () -> Bool

  /// Refusals for text that is no file here, as for a missing path or a folder. On the owner they
  /// leave the click to the external opener, as before.
  private static let externalOpenerCodes: Set<String> = [
    "link_not_a_file", "link_not_found", "link_is_directory",
  ]
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "TerminalLink")

  let side: LinkTiming.Side
  let pane: @MainActor (PaneContentID) -> (tabID: WorkspaceTabID, kind: PaneKind)?
  let cwd: @MainActor (PaneContentID, WorkspaceTabID, PaneKind) -> String?
  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  let previewPath: @MainActor (PaneContentID, WorkspaceTabID) -> String?
  /// Called at the click. The guard it returns is asked after the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> FocusGuard
  /// Scrolls the preview to the clicked line, whoever holds the keyboard by then.
  let reveal: @MainActor (PaneContentID, Int) -> Void
  let focus: @MainActor (PaneContentID, WorkspaceTabID) -> Void
  /// A viewer must not open a path of the same name on its own disk.
  let fallsBackToExternal: Bool
  /// The pane can arrive in a batch, a replay or a fresh snapshot; each fires this.
  let layoutChanges: LayoutChangeSignal
  var failed: @MainActor (PaneContentID, String) -> Void = Self.logFailure
  var paneWait: Duration = .seconds(3)

  /// False sends the link to the external opener.
  func open(_ text: String, in paneID: PaneContentID) async -> Bool {
    guard let source = pane(paneID), source.kind == .terminal || source.kind == .sshTerminal,
      case .file? = TerminalLinkTarget(text)
    else { return false }
    let click = LinkTiming.begin(side: side)
    return await LinkTiming.$click.withValue(click) {
      LinkTiming.log("click")
      let handled = await run(text, in: paneID, source: source, click: click)
      LinkTiming.log("outcome", handled.timing)
      // No preview will load for it, so later preview events must not be counted as its steps.
      if !handled.opened { LinkTiming.forget(click) }
      return handled.result
    }
  }

  private func run(
    _ text: String, in paneID: PaneContentID, source: (tabID: WorkspaceTabID, kind: PaneKind),
    click: LinkTiming.Click
  ) async -> (result: Bool, opened: Bool, timing: String) {
    let mayFocus = focusGuard(source.tabID)
    guard let send = sender() else {
      failed(paneID, "session_unavailable")
      GestureFailurePresenter.report("session_unavailable")
      return (true, false, "result=unavailable")
    }
    let request = TerminalLinkOpenRequest(
      tabID: source.tabID, sourcePaneID: paneID, text: text,
      cwd: cwd(paneID, source.tabID, source.kind))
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
      GestureFailurePresenter.report(code)
      return (true, false, "result=refused code=\(code)")
    }
    let replied = ContinuousClock.now
    LinkTiming.log("command_reply", since: sent, "ok=1 reused=\(opened.reused ? 1 : 0)")

    let preview = PaneContentID(opened.paneID)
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
    if let line = opened.line { reveal(preview, line) }
    guard mayFocus() else { return (true, true, "result=opened focus=0") }
    let claimStarted = ContinuousClock.now
    focus(preview, source.tabID)
    LinkTiming.log("focus_claimed", since: claimStarted)
    return (true, true, "result=opened focus=1")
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

  static func logFailure(pane _: PaneContentID, reason: String) {
    logger.notice("terminal_link.open_failed code=\(reason, privacy: .public)")
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { request in
      try await commands.openLink(
        tabID: request.tabID.rawValue, sourcePaneID: request.sourcePaneID.rawValue,
        text: request.text, cwd: request.cwd)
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

extension IbudoRuntime {
  func bindTerminalLinkOpening() {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    let opener = TerminalLinkOpener(
      side: .owner, pane: lookup.pane,
      cwd: { [weak self] paneID, tabID, kind in
        guard let context = self?.refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)
        else { return nil }
        return kind == .sshTerminal ? context.remoteCWD : context.localCWD
      },
      sender: { [weak self] in
        TerminalLinkOpener.sender(
          for: self?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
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
        guard let self, let context = actionContext(tabID: tabID) else { return }
        _ = focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction,
          scheduleFileWatchReconcile: false)
      },
      fallsBackToExternal: true, layoutChanges: layoutChanges)
    terminalRuntimeRegistry.bindOpenPathHandler { pane, text in
      await opener.open(text, in: pane)
    }
    terminalRuntimeRegistry.bindOpenURLRewriteHandler { [weak self] pane, text in
      self?.relayedTerminalLink(text, in: pane)
    }
  }

  /// The click keeps the focus while this window shows the tab and the keyboard stays on the pane
  /// it was on. A pane arriving on the stream does not move the keyboard.
  func terminalLinkFocusGuard(in tabID: WorkspaceTabID) -> TerminalLinkOpener.FocusGuard {
    let keyboardOwner = paneKeyboardOwner(in: tabID)
    return { [weak self] in
      guard let self else { return false }
      return remoteServers.activeGraph == nil && selectedWorkspaceTabStore.selectedTab?.id == tabID
        && paneKeyboardOwner(in: tabID) == keyboardOwner
    }
  }
}

extension ForwardedWorkspaceGraph {
  func bindTerminalLinkOpening() {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    let opener = TerminalLinkOpener(
      side: .viewer, pane: lookup.pane,
      cwd: { [weak self] paneID, tabID, kind in
        // A viewer's directory for an owner shell is a copy of the server's own, so the server's
        // is used: it is never older, and it has no home directory standing in for a missing one.
        guard kind == .sshTerminal, let registry = self?.terminalRuntimeRegistry else { return nil }
        return Self.linkCWD(
          tools: registry.remoteToolSnapshot(for: paneID), paneID: paneID,
          shell: registry.sshTrustedRemoteCWD(for: paneID)?.path)
      },
      sender: { [weak self] in TerminalLinkOpener.sender(for: self?.sessionWriter.sessionCommands) },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      previewPath: { paneID, tabID in
        TerminalLinkOpener.previewPath(of: lookup.record(paneID, tabID))
      },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      reveal: { [weak self] paneID, line in
        self?.files.previews.requestReveal(line: line, in: paneID)
      },
      focus: { [weak self] paneID, tabID in _ = self?.claimFocus(paneID, in: tabID) },
      fallsBackToExternal: false, layoutChanges: layoutChanges)
    terminalRuntimeRegistry.bindOpenPathHandler { pane, text in
      await opener.open(text, in: pane)
    }
    terminalRuntimeRegistry.bindOpenURLRewriteHandler { [weak self] pane, text in
      self?.relayedTerminalLink(text, in: pane)
    }
  }

  /// The folder relative links resolve against: the nvim, then tmux, folder the tools report, else
  /// the shell's, as the terminal context orders them.
  nonisolated static func linkCWD(tools: RemoteToolProviderSnapshot?, paneID: PaneContentID, shell: String?)
    -> String?
  {
    if let tools, tools.address.paneContentID == paneID.rawValue, tools.isFresh(at: Date()),
      let cwd = tools.selectedResourceTool?.cwd
    {
      return cwd
    }
    return shell
  }

  /// The click keeps the focus while this graph is shown on the same workspace and tab and no
  /// focus claim was made since.
  func terminalLinkFocusGuard(in tabID: WorkspaceTabID) -> TerminalLinkOpener.FocusGuard {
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
