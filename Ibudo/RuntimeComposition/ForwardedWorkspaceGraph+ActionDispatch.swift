import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

/// Routes actions through the forwarded workspace: the owner's capability and connection gates,
/// layout replay and post-dispatch reconciliation.
extension ForwardedWorkspaceGraph {
  func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    if sessionPersistenceCoordinator.replaysLayoutAction(request.id) {
      let result = sessionPersistenceCoordinator.dispatchLayoutAction(
        request, context: context ?? actionContext()
      ) { [weak self] request, context in
        guard let self, servicesAvailable else { return .unavailable(Self.offlineAction) }
        return replayLayoutAction(request, context: context, confirmation: confirmation)
      }
      didDispatch(request, result: result)
      return result
    }
    let result = sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
      for: request
    ) {
      if request.id == "pane.close" {
        return withRoutedPaneClose {
          ActionDispatcher(registry: actionRegistry).dispatch(
            request, context: context ?? actionContext(), confirmation: confirmation)
        }
      }
      return ActionDispatcher(registry: actionRegistry).dispatch(
        request, context: context ?? actionContext(), confirmation: confirmation)
    }
    didDispatch(request, result: result)
    return result
  }

  func dispatchAsync(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) async throws -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    let context = context ?? actionContext()
    let record = sessionPersistenceCoordinator.replaysLayoutAction(request.id)
      ? sessionPersistenceCoordinator.layoutActionRecorder(
        request, context: context, acknowledgedClose: true
      ) { [weak self] request, context in
        guard let self, servicesAvailable else { return .unavailable(Self.offlineAction) }
        return replayLayoutAction(request, context: context, confirmation: confirmation)
      } : nil
    let gitAtDispatch = git
    let result = try await ActionDispatcher(registry: actionRegistry).dispatchAsync(
      request, context: context, confirmation: confirmation
    ) { [self] operation in
      if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
      return sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
        for: request
      ) {
        if request.id == "pane.close" { return withRoutedPaneClose(perform: operation) }
        return operation()
      }
    }
    if (request.id.rawValue.hasPrefix("git.") || request.id.rawValue.hasPrefix("github.")),
      gitAtDispatch !== git
    {
      return .unavailable(Self.gitUnavailable)
    }
    if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
    record?(result)
    didDispatch(request, result: result)
    return result
  }

  private func replayLayoutAction(
    _ request: ActionRequest, context: ActionContextSnapshot, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let perform = {
      ActionDispatcher(registry: self.actionRegistry).dispatch(
        request, context: context, confirmation: confirmation)
    }
    let result = request.id == "pane.close" ? withRoutedPaneClose(perform: perform) : perform()
    refreshProjection()
    return result
  }

  func didDispatch(_ request: ActionRequest, result: ActionDispatchResult) {
    guard !retired, case .succeeded = result else { return }
    sessionPersistenceCoordinator.recordDispatch(request: request, result: result)
    refreshProjection()
    files.reconcile()
    tools.reconcile()
    git?.scheduleReconcile()
    git?.diff.scheduleReconcile()
    if isDisplayed { projection.refreshViewMenuAvailability() }
    switch request.id {
    case "workspace.select", "workspace.next", "workspace.previous", "workspace.create",
      "workspace.delete", "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous",
      "workspace_tab.goto", "workspace_tab.create", "workspace_tab.close":
      if isDisplayed {
        refreshManagedSSHViewers()
        focusSelectedPane()
      }
    default: break
    }
    switch request.id {
    case "pane.close", "workspace_tab.close", "workspace.delete":
      browserCoordinator.reconcileRuntimes()
    default: break
    }
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    if id.rawValue.hasPrefix("git.") || id == "workspace_tab.toggle_git_sidebar",
      git == nil || !ownsDisplayedGit()
    {
      return Self.gitUnavailable
    }
    guard servicesAvailable || allowsOfflineNavigation(id) else { return Self.offlineAction }
    if id.rawValue.hasPrefix("composer."), !isDisplayed { return Self.offlineAction }
    if id.rawValue.hasPrefix("github."), let github = git?.github, !github.supports(id) {
      return ActionUnavailable(
        reason: "Not supported by the remote server.",
        diagnosticCode: "remote_workspace_update_required")
    }
    let methods = CommandRoutingLaunchBootstrap.forwardedPaneMethods(for: id)
    guard methods.isSubset(of: handshake.info.methods) else {
      return ActionUnavailable(
        reason: "Update Ibudo on the remote server.",
        diagnosticCode: "remote_workspace_update_required")
    }
    return files.actionRefusal(id) ?? panels.actionRefusal(id)
  }

  // These actions act on the retained view and make no host service request.
  func allowsOfflineNavigation(_ id: ActionID) -> Bool {
    guard !retired else { return false }
    if ForwardedWorkspacePanels.sidebarMethods[id] != nil || id == ForwardedFilesRuntime.sidebarAction { return true }
    switch id {
    case "workspace.select", "workspace.next", "workspace.previous",
      "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous", "workspace_tab.goto",
      "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
      "pane.focus_in_slot", "pane.copy_id", "workspace_tab.toggle_git_sidebar":
      return true
    default:
      return false
    }
  }

  func withRoutedPaneClose<Result>(perform: () -> Result) -> Result {
    let previous = isRoutedPaneClose
    isRoutedPaneClose = true
    defer { isRoutedPaneClose = previous }
    return perform()
  }
}
