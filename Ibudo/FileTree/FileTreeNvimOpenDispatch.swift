import IbudoAppShell
import IbudoCommands
import IbudoCore

/// The Files panel dispatches synchronously, but opening in a remote nvim completes on the owner's
/// server or SSH session. The same action serves local, SSH and forwarded panes.
@MainActor
func dispatchFilesPanelNvimOpenIfAsync(
  _ request: ActionRequest, context: ActionContextSnapshot, runtime: IbudoRuntime,
  tracing: ActionDispatchTraceContext,
  showFailure: (@MainActor (String) async -> Void)? = nil
) -> ActionDispatchResult? {
  guard request.id == RemoteToolActions.openNvim else { return nil }
  let target = runtime.remoteServers.routedActionTarget
  let isStillShown = runtime.stillShowsServer
  let showFailure = showFailure ?? { message in
    await ImagePasteNotificationService.shared.notifyRemoteActionUnavailable(
      message: message, isStillShown: isStillShown)
  }
  Task { @MainActor in
    await RemoteServersRuntime.$actionTarget.withValue(target) {
      let result = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        request, context: context, runtime: runtime.commandRoutingRuntime,
        source: "file_tree", tracing: tracing)
      guard isStillShown() else { return }
      let message: String?
      switch result {
      case .unavailable(let unavailable): message = unavailable.reason
      case .failed(let failure): message = failure.message
      case .succeeded, .requiresConfirmation, nil: message = nil
      }
      if let message { await showFailure(message) }
    }
  }
  return .succeeded(ActionDispatchReceipt(actionID: request.id))
}
