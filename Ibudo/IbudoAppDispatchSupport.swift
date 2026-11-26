import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import SwiftUI

enum IbudoCommandMenuDescriptor {
  static let primaryViewCommandPlacement = CommandGroupPlacement.toolbar
}

struct UserDispatchOutcomeSinks {
  let activityEventStore: any ActivityEventSink
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let lifecycleRecorder: AppLifecycleRecording
}

@MainActor
func appActionTraceContext(
  runtime: IbudoRuntime,
  recorder: AppLifecycleRecording
) -> ActionDispatchTraceContext {
  let defaultTarget = runtime.remoteServers.routedActionTarget
  return ActionDispatchTraceContext(
    runtimeTraceRecorder: runtime.runtimeTraceRecorder,
    recorder: recorder,
    appendActivity: { result, request, context, traceContext in
      recordUserDispatchOutcome(
        result,
        request: request,
        context: context,
        traceContext: traceContext,
        target: RemoteServersRuntime.actionTarget ?? defaultTarget,
        sinks: UserDispatchOutcomeSinks(
          activityEventStore: runtime.activityEventStore,
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          lifecycleRecorder: recorder
        )
      )
    }
  )
}

@MainActor
@discardableResult
func recordUserDispatchOutcome(
  _ result: ActionDispatchResult,
  request: ActionRequest,
  context: ActionContextSnapshot,
  traceContext: RuntimeTraceContext?,
  target: RemoteServersRuntime.ActionTarget? = RemoteServersRuntime.actionTarget,
  sinks: UserDispatchOutcomeSinks
) -> Error? {
  guard !SSHSecretInsertionActionID.contains(request.id),
    !request.id.rawValue.hasPrefix("github.")
  else { return nil }
  CommandRoutingLaunchBootstrap.recordDispatchLifecycleWarning(
    result,
    request: request,
    recorder: sinks.lifecycleRecorder
  )
  guard request.id != "composer.send" else {
    return nil
  }
  return ActivityLaunchRecorder.record(
    result,
    request: request,
    context: context,
    store: sinks.activityEventStore,
    traceContext: traceContext,
    runtimeTraceRecorder: sinks.runtimeTraceRecorder,
    recorder: sinks.lifecycleRecorder,
    target: target
  )
}

@MainActor
func makeWorkspaceTabDispatchObserver(
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?,
  onProjectionRefresh: @escaping @MainActor () -> Void = {}
) -> ActionPostDispatchObserver {
  { request, result in
    #if !IBUDO_COMPONENT_TESTS
      if IbudoApp.shouldRefreshViewMenuAvailability(after: request.id) {
        projectionProvider()?.refreshViewMenuAvailability()
      }
    #endif

    let dispatchedWorkspaceAction =
      request.id.rawValue.hasPrefix("workspace.")
      || request.id.rawValue.hasPrefix("workspace_tab.")
    let completedWorkspaceTabClose: Bool
    if case .succeeded(let receipt) = result {
      completedWorkspaceTabClose = receipt.actionID.rawValue == "workspace_tab.close"
    } else {
      completedWorkspaceTabClose = false
    }

    guard dispatchedWorkspaceAction || completedWorkspaceTabClose else {
      return
    }

    projectionProvider()?.refresh()
    onProjectionRefresh()
  }
}

@MainActor
func makeWorkspaceTabStoreMutationObserver(
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?
) -> WorkspaceTabStoreMutationObserver {
  { _ in
    projectionProvider()?.refresh()
  }
}

@MainActor
func makeSessionPersistenceDispatchObserver(
  runtimeProvider: @escaping () -> IbudoRuntime?
) -> ActionPostDispatchObserver {
  { request, result in
    runtimeProvider()?.sessionPersistenceCoordinator?.recordDispatch(
      request: request,
      result: result
    )
  }
}

@MainActor
func makeSessionPersistenceWorkspaceTabMutationObserver(
  runtimeProvider: @escaping () -> IbudoRuntime?
) -> WorkspaceTabStoreMutationObserver {
  { notification in
    runtimeProvider()?.sessionPersistenceCoordinator?.recordWorkspaceTabStoreMutation(notification)
  }
}

@MainActor
func composeActionPostDispatchObservers(
  _ observers: ActionPostDispatchObserver?...
) -> ActionPostDispatchObserver {
  { request, result in
    for observer in observers {
      observer?(request, result)
    }
  }
}

@MainActor
func composeWorkspaceTabStoreMutationObservers(
  _ observers: WorkspaceTabStoreMutationObserver?...
) -> WorkspaceTabStoreMutationObserver {
  { notification in
    for observer in observers {
      observer?(notification)
    }
  }
}

@MainActor
func observeRuntimePostDispatch(
  runtime: IbudoRuntime,
  request: ActionRequest,
  result: ActionDispatchResult
) {
  runtime.postDispatchObserver?(request, result)
}

@MainActor
func syncWorkspaceTabProjectionAfterMutation(
  request: ActionRequest,
  result: ActionDispatchResult,
  projectionProvider: () -> WorkspaceTabActionContextProjection?,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) {
  projectionProvider()?.refresh()
  guard let model = projectionProvider()?.model else {
    return
  }
  syncNativeWorkspaceTabWindowTitles(
    from: model,
    windowAppearanceController: windowAppearanceController,
    nativeWindowCoordinator: nativeWindowCoordinator
  )
  nativeWindowCoordinator.syncSelection(after: request, result: result, model: model)
}

@MainActor
func installNativeTabSelectionDispatch(
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator,
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?,
  runtime: IbudoRuntime,
  lifecycleRecorder: AppLifecycleRecording,
  postDispatchObserver: @escaping ActionPostDispatchObserver
) {
  nativeWindowCoordinator.onWindowSelectionObserved = { window in
    guard let model = projectionProvider()?.model else { return }
    var dispatchedRequest: ActionRequest?
    let result = nativeWindowCoordinator.dispatchSelectionIfNeeded(
      for: window,
      currentSelectedTabID: model.selectedTabID
    ) { request in
      dispatchedRequest = request
      return runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: projectionProvider()?.actionContext(
            tabID: nativeWindowCoordinator.tabID(for: window) ?? model.selectedTabID,
            focusedWindowID: String(window.windowNumber)
          )
            ?? runtime.currentActionContext(
              focusedWindowID: String(window.windowNumber)
            ),
          runtime: runtime.commandRoutingRuntime,
          source: "native_tab_selection",
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
        )
      }
    }
    if let dispatchedRequest, let result {
      postDispatchObserver(dispatchedRequest, result)
    }
  }
}

@MainActor
func installNativeTabCreateDispatch(
  dispatcher: NativeWorkspaceTabCreateDispatcher,
  runtime: IbudoRuntime,
  lifecycleRecorder: AppLifecycleRecording,
  postDispatchObserver: @escaping ActionPostDispatchObserver
) {
  dispatcher.dispatch = {
    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
      createChildWindow: { _ in nil }
    )
    let context = AppShellRouteContextProvider.currentActionContext()
    var dispatchedRequest: ActionRequest?
    let result = bridge.dispatchNativeTabCreate { request in
      dispatchedRequest = request
      return runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: context,
          runtime: runtime.commandRoutingRuntime,
          source: "native_tab_button",
          tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
        )
      }
    }
    if let dispatchedRequest {
      postDispatchObserver(dispatchedRequest, result)
    }
  }
}
