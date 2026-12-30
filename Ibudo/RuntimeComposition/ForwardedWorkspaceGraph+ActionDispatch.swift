import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

/// Routes actions through the forwarded workspace: the owner's capability and connection gates,
/// followed by post-dispatch reconciliation.
extension ForwardedWorkspaceGraph {
  /// The app's own dispatcher never sees these refusals, so a refused send is reported here.
  private var actionDispatcher: ActionDispatcher {
    ActionDispatcher(
      registry: actionRegistry,
      availabilityRejectionObserver: { [weak self] request, context, unavailable in
        guard Thread.isMainThread, !unavailable.isRemoteWorkspaceRefusal else { return }
        MainActor.assumeIsolated {
          guard let self else { return }
          let store = self.workspaceStore
          ComposerActionHandlers.handleSendAvailabilityRejection(
            request: request, context: context, unavailable: unavailable,
            storeProvider: { store.selectedTabStore },
            refreshActionProjection: { [weak self] in self?.refreshProjection() },
            notifySendFailure: self.notifyComposerFailure)
        }
      })
  }

  func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    guard !isExpired(confirmation) else { return .unavailable(Self.offlineAction) }
    let result = actionDispatcher.dispatch(
      request, context: context ?? actionContext(), confirmation: confirmation)
    noteConfirmation(result)
    didDispatch(request, result: result)
    return result
  }

  private func isExpired(_ confirmation: ActionDispatchConfirmation) -> Bool {
    guard case .confirmed(let id) = confirmation else { return false }
    return expiredConfirmations.contains(id)
  }

  private func noteConfirmation(_ result: ActionDispatchResult) {
    guard case .requiresConfirmation(let prompt) = result else { return }
    openConfirmations.insert(prompt.id)
    expiredConfirmations.remove(prompt.id)
  }

  func dispatchAsync(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) async throws -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    guard !isExpired(confirmation) else { return .unavailable(Self.offlineAction) }
    let connection = connectionID
    let context = context ?? actionContext()
    let gitAtDispatch = git
    let generationAtDispatch = git?.generation
    let result = try await actionDispatcher.dispatchAsync(
      request, context: context, confirmation: confirmation
    ) { [self] operation in
      guard connection == connectionID else { return .unavailable(Self.offlineAction) }
      if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
      return operation()
    }
    // Git calls a repository it could not read again out of date, which hides the dropped link.
    if connection != connectionID, request.id.rawValue.hasPrefix("git."),
      case .unavailable(let refusal) = result, !refusal.isAlreadyTold,
      GestureFailurePresenter.unconfirmed(refusal.diagnosticCode) == nil
    {
      return .unavailable(Self.offlineAction)
    }
    // A finished action keeps its own result even if the link dropped since.
    guard case .requiresConfirmation = result else {
      didDispatch(request, result: result)
      return result
    }
    guard connection == connectionID else { return .unavailable(Self.offlineAction) }
    if (request.id.rawValue.hasPrefix("git.") || request.id.rawValue.hasPrefix("github.")),
      gitAtDispatch !== git || generationAtDispatch != git?.generation
    {
      return .unavailable(Self.gitUnavailable)
    }
    if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
    noteConfirmation(result)
    return result
  }

  func didDispatch(_ request: ActionRequest, result: ActionDispatchResult) {
    guard !retired, case .succeeded = result else { return }
    sessionPersistenceCoordinator.recordDispatch(request: request, result: result)
    refreshProjection()
    files.reconcile()
    tools.reconcile()
    git?.scheduleReconcile()
    if isDisplayed { git?.diff.scheduleReconcile() }
    if isDisplayed { projection.refreshViewMenuAvailability() }
    switch request.id {
    case "workspace.select", "workspace.next", "workspace.previous",
      "workspace.delete", "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous",
      "workspace_tab.goto":
      if isDisplayed {
        refreshManagedSSHViewers()
        focusSelectedPane()
      }
    default: break
    }
    if request.id == "workspace.delete" { browserCoordinator.reconcileRuntimes() }
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    if id.rawValue.hasPrefix("git.") || id == "workspace_tab.toggle_git_sidebar",
      git == nil || !ownsDisplayedGit()
    {
      return servicesAvailable ? Self.gitUnavailable : Self.offlineAction
    }
    guard servicesAvailable || allowsOfflineNavigation(id) else { return Self.offlineAction }
    if id.rawValue.hasPrefix("composer."), !isDisplayed { return Self.offlineAction }
    if id.rawValue.hasPrefix("github."), let github = git?.github, !github.supports(id) {
      return ActionUnavailable(
        reason: "Not supported by the linked server.",
        diagnosticCode: "remote_workspace_update_required")
    }
    let methods = CommandRoutingLaunchBootstrap.forwardedPaneMethods(for: id)
    // A server without programs sends no list, and refuses a command that names one.
    let lacksPrograms = id == "program.open" && handshake.info.programs == nil
    guard methods.isSubset(of: handshake.info.methods), !lacksPrograms else {
      return ActionUnavailable(
        reason: "Update ibùdó on the linked server.",
        diagnosticCode: "remote_workspace_update_required")
    }
    return files.actionRefusal(id) ?? panels.actionRefusal(id)
  }

  /// For display only: whether the window shows what `id` opens. Offline `actionRefusal` refuses
  /// everything, so this goes by what the server offers.
  func showsContent(for id: ActionID) -> Bool {
    if servicesAvailable { return actionRefusal(id) == nil }
    if id == "workspace_tab.toggle_git_sidebar" { return git != nil }
    return offers(
      ForwardedWorkspacePanels.sidebarMethods[id]
        ?? (id == ForwardedFilesRuntime.sidebarAction
          ? ForwardedFilesRuntime.treeMethods
          : CommandRoutingLaunchBootstrap.forwardedPaneMethods(for: id)))
  }

  // These actions act on the retained view and make no host service request.
  func allowsOfflineNavigation(_ id: ActionID) -> Bool {
    guard !retired else { return false }
    if ForwardedWorkspacePanels.sidebarMethods[id] != nil || id == ForwardedFilesRuntime.sidebarAction { return true }
    switch id {
    case "workspace.select", "workspace.next", "workspace.previous",
      "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous", "workspace_tab.goto",
      "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
      "pane.focus_in_slot", "pane.copy_id", "workspace_tab.toggle_git_sidebar",
      "file_preview.toggle_wrap", "file_preview.toggle_markdown":
      return true
    default:
      return false
    }
  }
}
