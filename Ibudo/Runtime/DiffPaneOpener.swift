import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

struct DiffPaneOpenRequest: Equatable, Sendable {
  let tabID: WorkspaceTabID
  /// The pane this Mac has selected in the tab, whose slot gets a new pane. Nil leaves it to the
  /// server.
  let sourcePaneID: PaneContentID?
  let context: DiffPaneContext
}

enum DiffPaneOpenOutcome: Equatable {
  case opened(PaneContentID)
  /// The server's refusal code, or why the command was not sent or its pane never came.
  case refused(String)
}

/// Opens a Diff pane through the session stream. The owner Mac and a viewer take the same path: the
/// server creates the pane, or names the one that already shows the state, and this Mac waits for
/// the pane to arrive on the stream, then focuses it. Only the Mac that asked focuses; a Mac that
/// merely receives the row does not. Each device supplies the parts that differ as closures.
@MainActor
struct DiffPaneOpener {
  typealias Sender = @MainActor (DiffPaneOpenRequest) async throws -> DiffOpenResult

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  /// Called at the click. The guard it returns is asked after the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  let focus: @MainActor (PaneContentID, WorkspaceTabID) -> Void
  let registerUserReadIntent: @MainActor (PaneContentID, CapturedDiffUserReadIntent) -> Void
  let activateFile: @MainActor (PaneContentID, String) -> Void
  let layoutChanges: LayoutChangeSignal
  var paneWait: Duration = .seconds(3)

  /// `mayFocus` is the guard made at the click, for a caller that sends later; by default it is
  /// made here. `activatesFile: false` leaves the file to the caller.
  func open(
    _ context: DiffPaneContext, in tabID: WorkspaceTabID, sourcePaneID: PaneContentID?,
    userReadIntent: CapturedDiffUserReadIntent? = nil,
    mayFocus: TerminalLinkOpener.FocusGuard? = nil, activatesFile: Bool = true
  ) async -> DiffPaneOpenOutcome {
    let mayFocus = mayFocus ?? focusGuard(tabID)
    guard let send = sender() else { return .refused("session_unavailable") }
    let opened: DiffOpenResult
    do {
      opened = try await send(
        DiffPaneOpenRequest(tabID: tabID, sourcePaneID: sourcePaneID, context: context))
    } catch {
      return .refused(TerminalLinkOpener.reason(error))
    }
    let paneID = PaneContentID(opened.paneID)
    guard
      await layoutChanges.wait(timeout: paneWait, until: { isPresent(paneID, tabID) })
    else { return .refused("pane_not_arrived") }
    if !opened.reused, let userReadIntent { registerUserReadIntent(paneID, userReadIntent) }
    if mayFocus() { focus(paneID, tabID) }
    if activatesFile, let file = context.selectedFile { activateFile(paneID, file) }
    return .opened(paneID)
  }

  /// What a refused open reports to an action's caller.
  static func unavailable(code: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: GestureFailurePresenter.unconfirmed(code) ?? "Diff pane could not be opened: \(code).",
      diagnosticCode: code)
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { request in
      try await commands.openDiff(
        tabID: request.tabID.rawValue, sourcePaneID: request.sourcePaneID?.rawValue,
        context: request.context)
    }
  }
}

extension IbudoRuntime {
  var diffPaneOpener: DiffPaneOpener {
    if let diffPaneOpenerOverride { return diffPaneOpenerOverride }
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return DiffPaneOpener(
      sender: { [weak self] in
        DiffPaneOpener.sender(
          for: self?.sessionCommandsForTesting
            ?? self?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      focus: { [weak self] paneID, tabID in
        guard let self, let context = actionContext(tabID: tabID) else { return }
        _ = focusPaneKeyboardOwner(paneID, tabID: tabID, context: context, reason: .paneFocusAction)
      },
      registerUserReadIntent: { [weak self] paneID, intent in
        self?.diffRuntimeCoordinator.registerCapturedUserReadIntent(intent, for: paneID)
      },
      activateFile: { [weak self] paneID, path in
        self?.diffRuntimeCoordinator.activateDiffFile(path, for: paneID)
      },
      layoutChanges: layoutChanges)
  }
}
