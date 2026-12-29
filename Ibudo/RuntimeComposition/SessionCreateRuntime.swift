import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import os

/// Creates a tab or a workspace. The owner Mac and a viewer take the same path: the server makes the
/// rows and they come back on the session stream, so nothing here changes the store except the
/// selection. This Mac waits for the new tab to arrive, then selects it if the user has not moved
/// since the action started.
@MainActor
struct SessionCreator {
  typealias Sender = @MainActor (Request) async throws -> SessionCreatedTab

  enum Request: Equatable, Sendable {
    case tab(source: PaneContentID, program: String? = nil, tabID: String? = nil)
    case workspace(name: String)
  }

  /// The tab or workspace the server made.
  struct Created: Equatable {
    let workspaceID: WorkspaceID
    let tabID: WorkspaceTabID
    let paneID: PaneContentID
    let isNewWorkspace: Bool
  }

  /// What the user is looking at: the shown workspace and the shown tab of the target workspace.
  private struct Selection: Equatable {
    let workspaceID: WorkspaceID
    let tabID: WorkspaceTabID?
  }

  @MainActor
  private final class CreateSequence {
    var latest = 0
  }

  private let sequence = CreateSequence()

  private static let logger = Logger(subsystem: "com.ibudo.app", category: "SessionCreate")

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let store: @MainActor () -> WorkspaceStore?
  let layoutChanges: LayoutChangeSignal
  var arrivalWait: Duration = .seconds(3)

  /// Selects what was created and gives its terminal the keyboard.
  typealias Select = @MainActor (Created) -> Void

  /// Returns once the tab is in the store. `workspaceID` is the workspace the action addresses; a
  /// refusal comes back as the action's `unavailable`.
  func createTab(
    from source: PaneContentID, in workspaceID: WorkspaceID, program: String? = nil,
    tabID: String? = nil, actionID: ActionID, select: @escaping Select
  ) async -> ActionDispatchResult {
    await create(
      .tab(source: source, program: program, tabID: tabID), in: workspaceID, actionID: actionID,
      select: select)
  }

  func createWorkspace(
    name: String, actionID: ActionID, select: @escaping Select
  ) async -> ActionDispatchResult {
    await create(.workspace(name: name), in: nil, actionID: actionID, select: select)
  }

  /// For callers that cannot wait: the creation goes on in the background and reports a late refusal.
  func startCreateTab(
    from source: PaneContentID, in workspaceID: WorkspaceID, actionID: ActionID,
    select: @escaping Select
  ) -> ActionDispatchResult {
    start(actionID, "tab") {
      await createTab(from: source, in: workspaceID, actionID: actionID, select: select)
    }
  }

  func startCreateWorkspace(
    name: String, actionID: ActionID, select: @escaping Select
  ) -> ActionDispatchResult {
    start(actionID, "workspace") {
      await createWorkspace(name: name, actionID: actionID, select: select)
    }
  }

  private func start(
    _ actionID: ActionID, _ subject: String, _ run: @escaping @MainActor () async -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard sender() != nil else { return Self.unavailable("session_unavailable", subject) }
    Task { @MainActor in
      if case .unavailable(let unavailable) = await run() {
        let code = unavailable.diagnosticCode
        Self.logger.notice("session_create.failed code=\(code, privacy: .public)")
        GestureFailurePresenter.report(code)
      }
    }
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private func create(
    _ request: Request, in workspaceID: WorkspaceID?, actionID: ActionID, select: Select
  ) async -> ActionDispatchResult {
    sequence.latest += 1
    let started = sequence.latest
    var subject = "tab"
    if case .workspace = request { subject = "workspace" }
    guard let send = sender(), let store = store() else {
      return Self.unavailable("session_unavailable", subject)
    }
    let clicked = selection(in: store, workspaceID: workspaceID)
    let reply: SessionCreatedTab
    do {
      reply = try await send(request)
    } catch {
      return Self.unavailable(TerminalLinkOpener.reason(error), subject)
    }
    let tabID = WorkspaceTabID(reply.tabID)
    let paneID = PaneContentID(reply.paneID)
    let present = TerminalLinkOpener.store(store).record
    guard
      await layoutChanges.wait(timeout: arrivalWait, until: { present(paneID, tabID) != nil }),
      let owner = store.workspace(containingTabID: tabID)
    else { return Self.unavailable("tab_not_arrived", subject) }
    let created = Created(
      workspaceID: owner.workspaceID, tabID: tabID, paneID: paneID,
      isNewWorkspace: reply.workspaceID != nil)
    if started == sequence.latest, clicked == selection(in: store, workspaceID: workspaceID) {
      select(created)
    }
    var details: [String: LocalControlJSONValue] = [
      "workspace_tab_id": .string(reply.tabID), "pane_id": .string(reply.paneID),
    ]
    if created.isNewWorkspace { details["workspace_id"] = .string(created.workspaceID.rawValue) }
    return .succeeded(ActionDispatchReceipt(actionID: actionID, details: details))
  }

  private func selection(in store: WorkspaceStore, workspaceID: WorkspaceID?) -> Selection {
    let target = store.workspaces.first { $0.id == (workspaceID ?? store.selectedWorkspaceID) }
    return Selection(
      workspaceID: store.selectedWorkspaceID, tabID: target?.tabStore.selectedTabID)
  }

  private static func unavailable(_ code: String, _ subject: String) -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: GestureFailurePresenter.creationReason(code)
          ?? "The \(subject) could not be created.",
        diagnosticCode: code))
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { request in
      switch request {
      case .tab(let source, let program, let tabID):
        try await commands.createTab(
          sourcePaneID: source.rawValue, program: program, tabID: tabID)
      case .workspace(let name): try await commands.createWorkspace(name: name)
      }
    }
  }
}
