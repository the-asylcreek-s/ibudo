import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import SwiftUI

enum IbudoCommandMenu: Equatable {
  case view
}

enum IbudoCommandMenuDescriptor {
  static let commandPaletteMenu = IbudoCommandMenu.view
  static let commandPaletteViewPlacement = CommandGroupPlacement.toolbar
}

struct UserDispatchOutcomeSinks {
  let activityEventStore: ActivityEventStore
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let lifecycleRecorder: AppLifecycleRecording
}

@MainActor
func appActionTraceContext(
  runtime: IbudoRuntime,
  recorder: AppLifecycleRecording
) -> ActionDispatchTraceContext {
  ActionDispatchTraceContext(
    runtimeTraceRecorder: runtime.runtimeTraceRecorder,
    recorder: recorder,
    appendActivity: { result, request, context, traceContext in
      recordUserDispatchOutcome(
        result,
        request: request,
        context: context,
        traceContext: traceContext,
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
  sinks: UserDispatchOutcomeSinks
) -> Error? {
  CommandRoutingLaunchBootstrap.recordDispatchLifecycleWarning(
    result,
    request: request,
    recorder: sinks.lifecycleRecorder
  )
  return ActivityLaunchRecorder.record(
    result,
    request: request,
    context: context,
    store: sinks.activityEventStore,
    traceContext: traceContext,
    runtimeTraceRecorder: sinks.runtimeTraceRecorder,
    recorder: sinks.lifecycleRecorder
  )
}

@MainActor
func makeWorkspaceTabDispatchObserver(
  runtimeProvider: @escaping () -> IbudoRuntime?,
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator,
  lifecycleRecorder: AppLifecycleRecording
) -> ActionPostDispatchObserver {
  { request, result in
    if IbudoApp.shouldRefreshViewMenuAvailability(after: request.id) {
      projectionProvider()?.refreshViewMenuAvailability()
    }

    guard request.id.rawValue.hasPrefix("workspace_tab.") else {
      return
    }
    syncWorkspaceTabProjectionAfterMutation(
      request: request,
      result: result,
      projectionProvider: projectionProvider,
      windowAppearanceController: windowAppearanceController,
      nativeWindowCoordinator: nativeWindowCoordinator
    )
    let bridge = WorkspaceTabWindowActionBridge(
      resolveActiveWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
      createChildWindow: { parentWindow in
        guard let runtime = runtimeProvider() else {
          return nil
        }
        guard let tabID = projectionProvider()?.model.selectedTabID else {
          return nil
        }
        return createNativeWorkspaceTabWindow(
          NativeWorkspaceTabWindowRequest(
            parentWindow: parentWindow,
            runtime: runtime,
            workspaceTabActionContextProjection: projectionProvider(),
            windowAppearanceController: windowAppearanceController,
            nativeWindowCoordinator: nativeWindowCoordinator,
            workspaceTabID: tabID
          )
        )
      },
      onMissingActiveWindow: {
        lifecycleRecorder.record(.warning("workspace_tab_create_missing_parent_window"))
      }
    )
    bridge.createWindowIfNeeded(request, after: result)
  }
}

@MainActor
func makeWorkspaceTabStoreMutationObserver(
  projectionProvider: @escaping () -> WorkspaceTabActionContextProjection?,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) -> WorkspaceTabStoreMutationObserver {
  { notification in
    syncWorkspaceTabProjectionAfterMutation(
      request: notification.workspaceTabAction,
      result: notification.result,
      projectionProvider: projectionProvider,
      windowAppearanceController: windowAppearanceController,
      nativeWindowCoordinator: nativeWindowCoordinator
    )
  }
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
      return RuntimeLaunchBootstrap.dispatchWithTrace(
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
      return RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: context,
        runtime: runtime.commandRoutingRuntime,
        source: "native_tab_button",
        tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
      )
    }
    if let dispatchedRequest {
      postDispatchObserver(dispatchedRequest, result)
    }
  }
}
