import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Opens a file preview by asking the server for the pane. The owner Mac and a viewer take the same
/// path: the server creates the pane, or names the one that already shows the file, and this Mac
/// waits for it to arrive on the session stream, then reveals the line and takes focus.
@MainActor
struct FilePreviewOpener {
  typealias Sender =
    @MainActor (WorkspaceTabID, PaneContentID, FilePreviewLocation) async throws -> (
      paneID: String, reused: Bool
    )

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  /// The pane to open next to when the context selects none.
  let firstPane: @MainActor (WorkspaceTabID) -> PaneContentID?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  /// Called at the open. The guard it returns is asked after the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  /// Scrolls the preview to a line, whoever holds the keyboard by then.
  let reveal: @MainActor (PaneContentID, Int) -> Void
  /// The window is the one the action came from.
  let focus: @MainActor (PaneContentID, WorkspaceTabID, _ focusedWindowID: String?) -> Void
  let layoutChanges: LayoutChangeSignal
  /// Runs once the pane is here, before the reveal.
  var arrived: @MainActor (PaneContentID) -> Void = { _ in }
  var failed: @MainActor (PaneContentID, String) -> Void = TerminalLinkOpener.logFailure
  var paneWait: Duration = .seconds(3)

  private struct Refused: Error { let code: String }

  private struct Request {
    let tabID: WorkspaceTabID
    let source: PaneContentID
    let location: FilePreviewLocation
    let line: Int?
    let focusedWindowID: String?
    let send: Sender
    let mayFocus: TerminalLinkOpener.FocusGuard
  }

  /// Returns when the preview is open. A refusal comes back as the action's `unavailable`.
  func open(
    _ location: FilePreviewLocation, line: Int?, context: ActionContextSnapshot,
    from source: PaneContentID? = nil
  ) async -> FilePreviewActionResult {
    do {
      return await run(try request(location, line, context, source))
    } catch {
      return .unavailable(Self.unavailable((error as? Refused)?.code ?? TerminalLinkOpener.reason(error)))
    }
  }

  /// For callers that cannot wait: what can be checked at once is returned, and the open goes on in
  /// the background. A refusal that comes later is reported.
  func start(
    _ location: FilePreviewLocation, line: Int?, context: ActionContextSnapshot,
    from source: PaneContentID? = nil
  ) -> FilePreviewActionResult {
    let request: Request
    do {
      request = try self.request(location, line, context, source)
    } catch {
      return .unavailable(Self.unavailable((error as? Refused)?.code ?? TerminalLinkOpener.reason(error)))
    }
    Task { @MainActor in
      if case .unavailable(let unavailable) = await run(request) {
        failed(request.source, unavailable.diagnosticCode)
        GestureFailurePresenter.report(
          unavailable.diagnosticCode, opening: request.location.path)
      }
    }
    return .succeeded
  }

  private func request(
    _ location: FilePreviewLocation, _ line: Int?, _ context: ActionContextSnapshot,
    _ source: PaneContentID?
  ) throws -> Request {
    guard let tabID = context.workspaceTab?.id,
      let source = source ?? context.selectedPane?.id ?? firstPane(tabID)
    else { throw Refused(code: "missing_workspace_tab") }
    guard let send = sender() else { throw Refused(code: "session_unavailable") }
    return Request(
      tabID: tabID, source: source, location: location, line: line,
      focusedWindowID: context.focusedWindowID, send: send,
      mayFocus: focusGuard(tabID))
  }

  private func run(_ request: Request) async -> FilePreviewActionResult {
    let opened: (paneID: String, reused: Bool)
    do {
      opened = try await request.send(request.tabID, request.source, request.location)
    } catch {
      return .unavailable(Self.unavailable(TerminalLinkOpener.reason(error)))
    }
    let preview = PaneContentID(opened.paneID)
    guard
      await layoutChanges.wait(
        timeout: paneWait, until: { isPresent(preview, request.tabID) })
    else { return .unavailable(Self.unavailable("pane_not_arrived")) }
    arrived(preview)
    if let line = request.line { reveal(preview, line) }
    if request.mayFocus() { focus(preview, request.tabID, request.focusedWindowID) }
    return .succeeded
  }

  private static func unavailable(_ code: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: GestureFailurePresenter.unconfirmed(code) ?? "The file preview could not be opened.",
      diagnosticCode: code)
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { tabID, source, location in
      try await commands.createPreview(
        tabID: tabID.rawValue, sourcePaneID: source.rawValue, location: location)
    }
  }

  static func firstPane(in workspaceStore: WorkspaceStore, _ tabID: WorkspaceTabID) -> PaneContentID? {
    workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs.first(where: { $0.id == tabID })?
      .paneContents.first?.id
  }
}

extension IbudoRuntime {
  func filePreviewOpener() -> FilePreviewOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return FilePreviewOpener(
      sender: { [weak self] in
        FilePreviewOpener.sender(
          for: self?.sessionCommandsForTesting
            ?? self?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
      },
      firstPane: { [weak self] tabID in
        self.flatMap { FilePreviewOpener.firstPane(in: $0.workspaceStore, tabID) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      reveal: { [weak self] paneID, line in
        self?.filePreviewRuntimeStore.requestReveal(line: line, in: paneID)
      },
      // The pane arrives after the action returned, so the watch on the focused preview starts here.
      focus: { [weak self] paneID, tabID, window in
        guard let self, let context = actionContext(tabID: tabID, focusedWindowID: window) else {
          return
        }
        _ = focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction)
      },
      layoutChanges: layoutChanges)
  }
}

extension ForwardedWorkspaceGraph {
  func filePreviewOpener() -> FilePreviewOpener {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return FilePreviewOpener(
      sender: { [weak self] in FilePreviewOpener.sender(for: self?.sessionWriter.sessionCommands) },
      firstPane: { [weak self] tabID in
        self.flatMap { FilePreviewOpener.firstPane(in: $0.workspaceStore, tabID) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      reveal: { [weak self] paneID, line in self?.files.previews.requestReveal(line: line, in: paneID) },
      focus: { [weak self] paneID, tabID, _ in _ = self?.claimFocus(paneID, in: tabID) },
      layoutChanges: layoutChanges)
  }
}
