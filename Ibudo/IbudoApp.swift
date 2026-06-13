import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import SwiftUI

enum AppDiagnosticsBootstrap {
  struct AppDiagnosticsRuntime {
    let traceRecorder: RuntimeTraceRecorder
    let writer: RuntimeTraceFileWriter?
  }

  struct TracedConfigurationBootstrap {
    let result: ConfigurationBootstrapResult?
    let traceContext: RuntimeTraceContext
  }

  struct TracedStorageBootstrap {
    let result: DatabaseBootstrapResult
    let traceContext: RuntimeTraceContext
  }

  static func runtime(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    writer: RuntimeTraceFileWriter? = nil
  ) -> AppDiagnosticsRuntime {
    if isRunningUnderXCTest(environment: environment) {
      return AppDiagnosticsRuntime(
        traceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        writer: nil
      )
    }

    let resolvedWriter =
      writer
      ?? RuntimeTraceFileWriter(traceURL: DiagnosticsPathResolver().runtimeTraceURL)

    return AppDiagnosticsRuntime(
      traceRecorder: RuntimeTraceRecorder(writer: resolvedWriter),
      writer: resolvedWriter
    )
  }

  static func runtimeTraceRecorder(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    writer: RuntimeTraceFileWriter? = nil
  ) -> RuntimeTraceRecorder {
    runtime(environment: environment, writer: writer).traceRecorder
  }

  static func bootstrapConfiguration(
    bootstrapper: ConfigurationBootstrapper = ConfigurationBootstrapper(),
    recorder: AppLifecycleRecording,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> ConfigurationBootstrapResult? {
    bootstrapConfigurationWithTrace(
      bootstrapper: bootstrapper,
      recorder: recorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    ).result
  }

  static func bootstrapConfigurationWithTrace(
    bootstrapper: ConfigurationBootstrapper = ConfigurationBootstrapper(),
    recorder: AppLifecycleRecording,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> TracedConfigurationBootstrap {
    let span = runtimeTraceRecorder.startSpan(name: "startup.configuration", category: .startup)
    let configuration = try? runtimeTraceRecorder.withSpan(
      name: "configuration.bootstrap",
      category: .startup,
      parent: span.context
    ) {
      ConfigurationLaunchBootstrap.bootstrap(bootstrapper: bootstrapper, recorder: recorder)
    }
    span.finish(status: .succeeded)
    return TracedConfigurationBootstrap(result: configuration ?? nil, traceContext: span.context)
  }

  static func bootstrapStorage(
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(),
    recorder: AppLifecycleRecording,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> DatabaseBootstrapResult {
    bootstrapStorageWithTrace(
      bootstrapper: bootstrapper,
      recorder: recorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    ).result
  }

  static func bootstrapStorageWithTrace(
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(),
    recorder: AppLifecycleRecording,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> TracedStorageBootstrap {
    let span = runtimeTraceRecorder.startSpan(name: "startup.storage", category: .startup)
    let storage = StorageLaunchBootstrap.bootstrap(bootstrapper: bootstrapper, recorder: recorder)
    span.finish(status: .succeeded)
    return TracedStorageBootstrap(result: storage, traceContext: span.context)
  }

  static func pruneRuntimeTraceStorage(
    for configuration: ConfigurationBootstrapResult?,
    using writer: RuntimeTraceFileWriter?
  ) {
    guard let writer else { return }

    let retentionDays =
      configuration?.config.storage.runtimeLogRetentionDays
      ?? RuntimeTraceRetentionPolicy.default.retentionDays
    writer.prune(policy: RuntimeTraceRetentionPolicy(retentionDays: retentionDays))
  }

  static func isRunningUnderXCTest(environment: [String: String]) -> Bool {
    environment["XCTestConfigurationFilePath"] != nil
      || environment["XCTestSessionIdentifier"] != nil
  }
}

@MainActor
struct WorkspaceTabWindowActionBridge {
  private static let workspaceTabCreateActionID: ActionID = "workspace_tab.create"

  let resolveActiveWindow: () -> NSWindow?
  let createChildWindow: (_ parentWindow: NSWindow) -> NSWindow?
  let onMissingActiveWindow: () -> Void

  init(
    resolveActiveWindow: @escaping () -> NSWindow?,
    createChildWindow: @escaping (_ parentWindow: NSWindow) -> NSWindow?,
    onMissingActiveWindow: @escaping () -> Void = {}
  ) {
    self.resolveActiveWindow = resolveActiveWindow
    self.createChildWindow = createChildWindow
    self.onMissingActiveWindow = onMissingActiveWindow
  }

  func createWindowIfNeeded(
    _ request: ActionRequest,
    after result: ActionDispatchResult
  ) {
    guard request.id == Self.workspaceTabCreateActionID else {
      return
    }
    guard case .succeeded = result else {
      return
    }
    guard let parentWindow = resolveActiveWindow() else {
      onMissingActiveWindow()
      return
    }

    _ = createChildWindow(parentWindow)
  }

  func dispatchNativeTabCreate(
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    dispatch(ActionRequest(id: Self.workspaceTabCreateActionID))
  }
}

@MainActor
private final class NativeWorkspaceTabCreateDispatcher {
  var dispatch: (() -> Void)?

  func requestCreate() {
    dispatch?()
  }
}

@MainActor
private final class WeakWindowReference {
  weak var window: NSWindow?

  init(_ window: NSWindow) {
    self.window = window
  }
}

@MainActor
final class WorkspaceTabNativeWindowCoordinator {
  var onWindowSelectionObserved: ((NSWindow) -> Void)?

  private let recorder: AppLifecycleRecording
  private var tabIDsByWindow: [ObjectIdentifier: WorkspaceTabID] = [:]
  private var windowsByTabID: [WorkspaceTabID: WeakWindowReference] = [:]
  private var selectionObserversByWindow: [ObjectIdentifier: [NSObjectProtocol]] = [:]
  private var programmaticSelectionsByWindow: [ObjectIdentifier: WorkspaceTabID] = [:]

  init(recorder: AppLifecycleRecording) {
    self.recorder = recorder
  }

  func register(_ window: NSWindow, tabID: WorkspaceTabID) {
    let windowID = ObjectIdentifier(window)
    if tabIDsByWindow[windowID] == tabID {
      installSelectionObservers(for: window, windowID: windowID)
      return
    }
    tabIDsByWindow[windowID] = tabID
    windowsByTabID[tabID] = WeakWindowReference(window)
    recorder.record(.warning("native_tab_window_registered"))
    installSelectionObservers(for: window, windowID: windowID)
  }

  func unregister(_ window: NSWindow) {
    let windowID = ObjectIdentifier(window)
    guard let tabID = tabIDsByWindow.removeValue(forKey: windowID) else {
      programmaticSelectionsByWindow.removeValue(forKey: windowID)
      removeSelectionObservers(for: windowID)
      return
    }

    if windowsByTabID[tabID]?.window === window {
      windowsByTabID.removeValue(forKey: tabID)
    }
    programmaticSelectionsByWindow.removeValue(forKey: windowID)
    removeSelectionObservers(for: windowID)
    recorder.record(.warning("native_tab_window_unregistered"))
  }

  func tabID(for window: NSWindow) -> WorkspaceTabID? {
    tabIDsByWindow[ObjectIdentifier(window)]
  }

  func window(for tabID: WorkspaceTabID) -> NSWindow? {
    windowsByTabID[tabID]?.window
  }

  func selectNativeWindow(for tabID: WorkspaceTabID) {
    guard let window = window(for: tabID) else {
      recorder.record(.warning("native_tab_selection_missing_window"))
      return
    }

    recorder.record(.warning("native_tab_window_selection_requested"))
    programmaticSelectionsByWindow[ObjectIdentifier(window)] = tabID
    window.makeKeyAndOrderFront(nil)
  }

  func syncSelection(
    after request: ActionRequest,
    result: ActionDispatchResult,
    model: WorkspaceTabStripModel
  ) {
    guard case .succeeded = result else {
      return
    }
    guard Self.shouldSyncNativeSelection(after: request.id) else {
      return
    }

    selectNativeWindow(for: model.selectedTabID)
  }

  func selectionRequest(
    for window: NSWindow,
    currentSelectedTabID: WorkspaceTabID?
  ) -> ActionRequest? {
    guard let tabID = tabID(for: window) else {
      recorder.record(.warning("native_tab_selection_missing_mapping"))
      return nil
    }

    recorder.record(.warning("native_tab_selection_observed"))
    let windowID = ObjectIdentifier(window)

    if programmaticSelectionsByWindow[windowID] == tabID {
      programmaticSelectionsByWindow.removeValue(forKey: windowID)
      recorder.record(.warning("native_tab_selection_programmatic"))
      return nil
    }

    guard currentSelectedTabID != tabID else {
      recorder.record(.warning("native_tab_selection_already_current"))
      return nil
    }

    return ActionRequest(
      id: "workspace_tab.select",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
  }

  func dispatchSelectionIfNeeded(
    for window: NSWindow,
    currentSelectedTabID: WorkspaceTabID?,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult? {
    guard
      let request = selectionRequest(
        for: window,
        currentSelectedTabID: currentSelectedTabID
      )
    else {
      return nil
    }

    let result = dispatch(request)
    recorder.record(.warning("native_tab_selection_dispatched"))
    return result
  }

  func syncTitles(
    from model: WorkspaceTabStripModel,
    windowAppearanceController: WindowAppearanceController
  ) {
    for tab in model.tabs {
      guard let window = window(for: tab.id) else { continue }
      window.title = tab.title
      windowAppearanceController.apply(to: window)
    }
  }

  private static func shouldSyncNativeSelection(after actionID: ActionID) -> Bool {
    switch actionID {
    case "workspace_tab.select",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.first",
      "workspace_tab.last":
      true
    default:
      false
    }
  }

  private func installSelectionObservers(for window: NSWindow, windowID: ObjectIdentifier) {
    guard selectionObserversByWindow[windowID] == nil else { return }

    let selectionObservers = [
      NSWindow.didBecomeMainNotification,
      NSWindow.didBecomeKeyNotification,
    ].map { notification in
      NotificationCenter.default.addObserver(
        forName: notification,
        object: window,
        queue: .main
      ) { [weak self, weak window] _ in
        MainActor.assumeIsolated { [weak self, weak window] in
          guard let self, let window else { return }
          self.onWindowSelectionObserved?(window)
        }
      }
    }

    let closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { [weak self, weak window] _ in
      MainActor.assumeIsolated { [weak self, weak window] in
        guard let self, let window else { return }
        self.unregister(window)
      }
    }

    selectionObserversByWindow[windowID] = selectionObservers + [closeObserver]
  }

  private func removeSelectionObservers(for windowID: ObjectIdentifier) {
    guard let observers = selectionObserversByWindow.removeValue(forKey: windowID) else {
      return
    }

    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
  }
}

@MainActor
private func workspaceTabWindowTitle(from context: ActionContextSnapshot, fallback: String)
  -> String
{
  guard let title = context.workspaceTab?.title.trimmingCharacters(in: .whitespacesAndNewlines),
    !title.isEmpty
  else {
    return fallback
  }
  return title
}

@MainActor
func workspaceTabWindowTitleContext(
  for window: NSWindow,
  windowActionContext: (NSWindow) -> ActionContextSnapshot?,
  currentActionContext: () -> ActionContextSnapshot
) -> ActionContextSnapshot {
  windowActionContext(window) ?? currentActionContext()
}

@MainActor
private func syncNativeWorkspaceTabWindowTitles(
  from model: WorkspaceTabStripModel,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
) {
  nativeWindowCoordinator.syncTitles(
    from: model,
    windowAppearanceController: windowAppearanceController
  )
}

@MainActor
private func createNativeWorkspaceTabWindow(
  parentWindow: NSWindow,
  runtime: IbudoRuntime,
  workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?,
  windowAppearanceController: WindowAppearanceController,
  nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator,
  workspaceTabID: WorkspaceTabID
) -> NSWindow {
  let child = NSWindow(
    contentRect: parentWindow.frame,
    styleMask: parentWindow.styleMask,
    backing: .buffered,
    defer: false
  )
  nativeWindowCoordinator.register(child, tabID: workspaceTabID)
  let currentActionContext = {
    workspaceTabActionContextProjection?.actionContext(
      tabID: workspaceTabID,
      focusedWindowID: String(child.windowNumber)
    ) ?? runtime.currentActionContext(focusedWindowID: String(child.windowNumber))
  }
  child.title = workspaceTabWindowTitle(
    from: currentActionContext(),
    fallback: parentWindow.title
  )
  child.contentView = NSHostingView(
    rootView: MainWindowView(
      commandPaletteController: runtime.commandPaletteController,
      currentActionContext: currentActionContext,
      currentBonsplitSurface: {
        workspaceTabActionContextProjection?.bonsplitSurface(for: workspaceTabID)
      },
      onWindowResolved: { window in
        nativeWindowCoordinator.register(window, tabID: workspaceTabID)
        windowAppearanceController.apply(to: window)
        (NSApp.delegate as? AppDelegate)?.observeMainWindow(window)
      }
    )
  )

  windowAppearanceController.apply(to: child)
  parentWindow.addTabbedWindow(child, ordered: .above)
  if let model = workspaceTabActionContextProjection?.model {
    nativeWindowCoordinator.syncTitles(
      from: model,
      windowAppearanceController: windowAppearanceController
    )
  }
  child.makeKeyAndOrderFront(nil)
  return child
}

enum IbudoCommandMenu: Equatable {
  case view
}

enum IbudoCommandMenuDescriptor {
  static let commandPaletteMenu = IbudoCommandMenu.view
  static let commandPaletteViewPlacement = CommandGroupPlacement.toolbar
}

@MainActor
private func appActionTraceContext(
  runtime: IbudoRuntime,
  recorder: AppLifecycleRecording
) -> ActionDispatchTraceContext {
  ActionDispatchTraceContext(
    runtimeTraceRecorder: runtime.runtimeTraceRecorder,
    recorder: recorder,
    appendActivity: { result, request, context, traceContext in
      ActivityLaunchRecorder.record(
        result,
        request: request,
        context: context,
        store: runtime.activityEventStore,
        traceContext: traceContext,
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        recorder: recorder
      )
    }
  )
}

@MainActor
private func makeWorkspaceTabDispatchObserver(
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
    projectionProvider()?.refresh()
    if let model = projectionProvider()?.model {
      syncNativeWorkspaceTabWindowTitles(
        from: model,
        windowAppearanceController: windowAppearanceController,
        nativeWindowCoordinator: nativeWindowCoordinator
      )
      nativeWindowCoordinator.syncSelection(after: request, result: result, model: model)
    }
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
          parentWindow: parentWindow,
          runtime: runtime,
          workspaceTabActionContextProjection: projectionProvider(),
          windowAppearanceController: windowAppearanceController,
          nativeWindowCoordinator: nativeWindowCoordinator,
          workspaceTabID: tabID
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
private func installNativeTabSelectionDispatch(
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
private func installNativeTabCreateDispatch(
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

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController: WindowAppearanceController
  @MainActor private let nativeWindowCoordinator: WorkspaceTabNativeWindowCoordinator
  @MainActor private let nativeWorkspaceTabCreateDispatcher: NativeWorkspaceTabCreateDispatcher
  @MainActor private let runtime: IbudoRuntime?
  @MainActor private let lifecycleRecorder: DiagnosticLifecycleRecorder
  @State private var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?

  init() {
    let diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
    self.lifecycleRecorder = lifecycleRecorder
    let nativeWindowCoordinator = WorkspaceTabNativeWindowCoordinator(recorder: lifecycleRecorder)
    self.nativeWindowCoordinator = nativeWindowCoordinator
    let nativeWorkspaceTabCreateDispatcher = NativeWorkspaceTabCreateDispatcher()
    self.nativeWorkspaceTabCreateDispatcher = nativeWorkspaceTabCreateDispatcher
    let windowAppearanceController = WindowAppearanceController(
      recorder: lifecycleRecorder,
      onNativeTabCreateRequested: {
        nativeWorkspaceTabCreateDispatcher.requestCreate()
      }
    )
    self.windowAppearanceController = windowAppearanceController
    let configurationBootstrap = AppDiagnosticsBootstrap.bootstrapConfigurationWithTrace(
      recorder: lifecycleRecorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    let configuration = configurationBootstrap.result
    let storageBootstrap = AppDiagnosticsBootstrap.bootstrapStorageWithTrace(
      recorder: lifecycleRecorder,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
    let storage = storageBootstrap.result
    do {
      let activityStore = ActivityEventStore(database: storage.database)
      ActivityLaunchRecorder.recordStartup(
        configuration: configuration,
        storage: storage,
        store: activityStore,
        configurationTraceContext: configurationBootstrap.traceContext,
        storageTraceContext: storageBootstrap.traceContext,
        runtimeTraceRecorder: runtimeTraceRecorder,
        recorder: lifecycleRecorder
      )
      AppDiagnosticsBootstrap.pruneRuntimeTraceStorage(
        for: configuration,
        using: diagnosticsRuntime.writer
      )
      var runtimeForPostDispatchObserver: IbudoRuntime?
      var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
      let observeWorkspaceTabDispatch = makeWorkspaceTabDispatchObserver(
        runtimeProvider: { runtimeForPostDispatchObserver },
        projectionProvider: { workspaceTabActionContextProjection },
        windowAppearanceController: windowAppearanceController,
        nativeWindowCoordinator: nativeWindowCoordinator,
        lifecycleRecorder: lifecycleRecorder
      )
      let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: storage.database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityStore,
        postDispatchObserver: observeWorkspaceTabDispatch,
        recorder: lifecycleRecorder
      )
      runtimeForPostDispatchObserver = initializedRuntime
      workspaceTabActionContextProjection = WorkspaceTabActionContextProjection(
        workspaceTabStore: initializedRuntime.workspaceTabStore,
        paneLayoutLifecycleRecorder: initializedRuntime.workspaceTabLifecycleRecorder
          as? PaneLayoutLifecycleRecording,
        bonsplitSurfaceRegistry: initializedRuntime.bonsplitWorkspaceTabSurfaceRegistry,
        dispatchAction: { request in
          let context = initializedRuntime.currentActionContext(focusedWindowID: "main-window")
          let result = RuntimeLaunchBootstrap.dispatchWithTrace(
            request,
            context: context,
            runtime: initializedRuntime.commandRoutingRuntime,
            source: "pane_surface",
            tracing: appActionTraceContext(runtime: initializedRuntime, recorder: lifecycleRecorder)
          )
          observeWorkspaceTabDispatch(request, result)
          workspaceTabActionContextProjection?.refresh()
          return result
        }
      )
      installNativeTabSelectionDispatch(
        nativeWindowCoordinator: nativeWindowCoordinator,
        projectionProvider: { workspaceTabActionContextProjection },
        runtime: initializedRuntime,
        lifecycleRecorder: lifecycleRecorder,
        postDispatchObserver: observeWorkspaceTabDispatch
      )
      installNativeTabCreateDispatch(
        dispatcher: nativeWorkspaceTabCreateDispatcher,
        runtime: initializedRuntime,
        lifecycleRecorder: lifecycleRecorder,
        postDispatchObserver: observeWorkspaceTabDispatch
      )
      runtime = initializedRuntime
      _workspaceTabActionContextProjection = State(
        initialValue: workspaceTabActionContextProjection
      )
    } catch {
      lifecycleRecorder.record(
        .warning(
          "runtime.bootstrap.failed \(LaunchFailureDetail.format(error))"
        ))
      runtime = nil
      _workspaceTabActionContextProjection = State(initialValue: nil)
    }
  }

  var body: some Scene {
    WindowGroup {
      let windowActionContext: (NSWindow) -> ActionContextSnapshot? = { window in
        guard let tabID = nativeWindowCoordinator.tabID(for: window) else {
          return nil
        }
        return workspaceTabActionContextProjection?.actionContext(
          tabID: tabID,
          focusedWindowID: String(window.windowNumber)
        ) ?? runtime?.currentActionContext(focusedWindowID: String(window.windowNumber))
      }
      let currentActionContext = {
        if let activeWindow = NSApp.keyWindow ?? NSApp.mainWindow,
          let context = windowActionContext(activeWindow)
        {
          return context
        }
        return workspaceTabActionContextProjection?.actionContext(
          focusedWindowID: "main-window"
        ) ?? runtime?.currentActionContext(focusedWindowID: "main-window")
          ?? ActionContextSnapshot()
      }

      let onWindowResolved: (NSWindow) -> Void = { window in
        if nativeWindowCoordinator.tabID(for: window) == nil,
          let tabID = workspaceTabActionContextProjection?.model.selectedTabID
            ?? runtime?.workspaceTabStore.selectedTabID
        {
          nativeWindowCoordinator.register(window, tabID: tabID)
        }
        window.title = workspaceTabWindowTitle(
          from: workspaceTabWindowTitleContext(
            for: window,
            windowActionContext: windowActionContext,
            currentActionContext: currentActionContext
          ),
          fallback: WindowAppearancePlan.default.title
        )
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        AppShellRouteContextProvider.currentActionContext = currentActionContext
        AppShellRouteContextProvider.actionContextForWindow = windowActionContext
        NativeShortcutBridge.install { event in
          guard let runtime else {
            return false
          }
          let routeContext = AppShellRouteContextProvider.routeContext(for: event)
          return CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
            event: event,
            runtime: runtime.commandRoutingRuntime,
            routeContext: routeContext,
            runtimeTraceRecorder: runtime.runtimeTraceRecorder,
            recorder: lifecycleRecorder,
            recordActivity: { _ in },
            appendActivity: { result, request, context, traceContext in
              ActivityLaunchRecorder.record(
                result,
                request: request,
                context: context,
                store: runtime.activityEventStore,
                traceContext: traceContext,
                runtimeTraceRecorder: runtime.runtimeTraceRecorder,
                recorder: lifecycleRecorder
              )
            },
            postDispatchObserver: runtime.postDispatchObserver
          )
        }
        CommandRoutingLaunchBootstrap.install(
          runtime: runtime?.commandRoutingRuntime,
          mainWindow: window,
          runtimeTraceRecorder: runtime?.runtimeTraceRecorder,
          recorder: lifecycleRecorder,
          recordActivity: { _ in },
          appendActivity: { result, request, context, traceContext in
            guard let runtime else {
              return nil
            }
            return ActivityLaunchRecorder.record(
              result,
              request: request,
              context: context,
              store: runtime.activityEventStore,
              traceContext: traceContext,
              runtimeTraceRecorder: runtime.runtimeTraceRecorder,
              recorder: lifecycleRecorder
            )
          },
          postDispatchObserver: runtime?.postDispatchObserver
        )
      }

      MainWindowView(
        commandPaletteController: runtime?.commandPaletteController,
        currentActionContext: currentActionContext,
        currentBonsplitSurface: {
          if let activeWindow = NSApp.keyWindow ?? NSApp.mainWindow,
            let tabID = nativeWindowCoordinator.tabID(for: activeWindow)
          {
            return workspaceTabActionContextProjection?.bonsplitSurface(for: tabID)
          }
          return workspaceTabActionContextProjection?.selectedBonsplitSurface()
        },
        onWindowResolved: onWindowResolved
      )
    }
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .printItem) {}
      CommandGroup(replacing: .newItem) {}
      CommandGroup(after: IbudoCommandMenuDescriptor.commandPaletteViewPlacement) {
        commandPaletteMenuButton
        Divider()
        viewMenuCommands
      }
      InspectorCommands()
    }
  }
}

extension IbudoApp {
  static func shouldRefreshViewMenuAvailability(after actionID: ActionID) -> Bool {
    actionID.rawValue.hasPrefix("pane.") || actionID.rawValue.hasPrefix("workspace_tab.")
  }

  struct NativeMenuShortcutDescriptor: Equatable {
    let key: Key
    let modifiers: EventModifiers

    enum Key: Equatable {
      case character(Character)
      case leftArrow
      case rightArrow
      case upArrow
      case downArrow
      case tab
      case returnKey
      case escape
      case delete
      case space

      var keyEquivalent: KeyEquivalent {
        switch self {
        case .character(let key):
          KeyEquivalent(key)
        case .leftArrow:
          .leftArrow
        case .rightArrow:
          .rightArrow
        case .upArrow:
          .upArrow
        case .downArrow:
          .downArrow
        case .tab:
          .tab
        case .returnKey:
          .return
        case .escape:
          .escape
        case .delete:
          .delete
        case .space:
          KeyEquivalent(" ")
        }
      }
    }
  }

  struct KeyboardMenuShortcutEvent {
    let event: NSEvent
    let keyEvent: ShortcutKeyEvent
  }

  static func keyboardMenuShortcutEvent(from event: NSEvent?) -> KeyboardMenuShortcutEvent? {
    guard let event, event.type == .keyDown else {
      return nil
    }

    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return nil
    }

    return KeyboardMenuShortcutEvent(event: event, keyEvent: keyEvent)
  }

  static func nativeMenuShortcutDescriptor(
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> NativeMenuShortcutDescriptor? {
    guard let shortcut = shortcutMap?.primaryShortcut(for: actionID)?.shortcut else {
      return nil
    }
    return nativeMenuShortcutDescriptor(for: shortcut)
  }

  static func nativeMenuShortcutDescriptor(for shortcut: Shortcut)
    -> NativeMenuShortcutDescriptor?
  {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return nil
    }

    var modifiers: EventModifiers = []
    for modifier in components.modifiers {
      switch modifier {
      case ShortcutModifierName.command:
        modifiers.insert(.command)
      case ShortcutModifierName.control:
        modifiers.insert(.control)
      case ShortcutModifierName.option:
        modifiers.insert(.option)
      case ShortcutModifierName.shift:
        modifiers.insert(.shift)
      default:
        return nil
      }
    }

    guard let key = nativeMenuShortcutKey(for: components.key) else {
      return nil
    }
    return NativeMenuShortcutDescriptor(key: key, modifiers: modifiers)
  }

  @ViewBuilder
  static func applyNativeMenuShortcut<V: View>(
    _ view: V,
    descriptor: NativeMenuShortcutDescriptor?
  ) -> some View {
    if let descriptor {
      view.keyboardShortcut(descriptor.key.keyEquivalent, modifiers: descriptor.modifiers)
    } else {
      view
    }
  }

  @ViewBuilder
  fileprivate var commandPaletteMenuButton: some View {
    let title = Self.menuTitle(
      "Command Palette",
      for: "command_palette.open",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: "command_palette.open",
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )

    let button = Button(title) {
      dispatchCommandPaletteMenuAction()
    }

    Self.applyNativeMenuShortcut(button, descriptor: descriptor)
  }

  fileprivate var viewMenuCommands: some View {
    viewMenuCommands(
      availabilityRevision: workspaceTabActionContextProjection?.viewMenuAvailabilityRevision ?? 0
    )
  }

  @ViewBuilder
  fileprivate func viewMenuCommands(availabilityRevision: Int) -> some View {
    ForEach(Array(AppShellViewMenuDescriptor.sections.enumerated()), id: \.element.title) {
      index, section in
      if index > 0 {
        Divider()
      }
      ForEach(section.items, id: \.actionID) { item in
        viewMenuCommandButton(item, availabilityRevision: availabilityRevision)
      }
    }
  }

  @ViewBuilder
  fileprivate func viewMenuCommandButton(
    _ item: AppShellViewMenuDescriptor.Item,
    availabilityRevision: Int
  ) -> some View {
    let descriptor = Self.nativeMenuShortcutDescriptor(
      for: item.actionID,
      shortcutMap: runtime?.commandRoutingRuntime.shortcutMap
    )
    let button = Button(
      viewMenuTitle(for: item),
      action: {
        dispatchViewMenuAction(item.actionID)
      })
    let buttonWithShortcut = Self.applyNativeMenuShortcut(button, descriptor: descriptor)

    buttonWithShortcut.disabled(
      !isViewMenuActionAvailable(
        item.actionID,
        availabilityRevision: availabilityRevision
      )
    )
  }

  fileprivate func dispatchCommandPaletteMenuAction() {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }

    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = ActionRequest(id: "command_palette.open")
    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: runtime.runtimeTraceRecorder,
        recorder: lifecycleRecorder,
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext,
            runtimeTraceRecorder: runtime.runtimeTraceRecorder,
            recorder: lifecycleRecorder
          )
        }
      )
    )
  }

  fileprivate func dispatchKeyboardMenuShortcutIfPresent() -> Bool {
    guard let runtime else {
      return false
    }
    guard let shortcutEvent = Self.keyboardMenuShortcutEvent(from: NSApp.currentEvent) else {
      return false
    }

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent.event,
      keyEvent: shortcutEvent.keyEvent,
      runtime: runtime.commandRoutingRuntime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent.event),
      runtimeTraceRecorder: runtime.runtimeTraceRecorder,
      recorder: lifecycleRecorder,
      recordActivity: { _ in },
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: runtime.activityEventStore,
          traceContext: traceContext,
          runtimeTraceRecorder: runtime.runtimeTraceRecorder,
          recorder: lifecycleRecorder
        )
      },
      postDispatchObserver: runtime.postDispatchObserver
    )

    return Self.keyboardMenuShortcutSuppressesMenuAction(for: decision)
  }

  static func keyboardMenuShortcutSuppressesMenuAction(
    for decision: ShortcutRouteDecision
  ) -> Bool {
    if case .dispatch = decision {
      return true
    }
    return false
  }

  fileprivate func viewMenuTitle(for item: AppShellViewMenuDescriptor.Item) -> String {
    let shortcutMap = runtime?.commandRoutingRuntime.shortcutMap
    return Self.menuTitle(item.title, for: item.actionID, shortcutMap: shortcutMap)
  }

  fileprivate func dispatchViewMenuAction(_ actionID: ActionID) {
    if CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(NSApp.currentEvent) {
      return
    }
    if dispatchKeyboardMenuShortcutIfPresent() {
      return
    }
    guard let runtime else {
      return
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request: ActionRequest
    if actionID == "pane.rename" {
      guard let renameRequest = paneRenameRequest(context: context) else {
        return
      }
      request = renameRequest
    } else {
      request = Self.viewMenuActionRequest(for: actionID, context: context)
    }
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: lifecycleRecorder)
    )
    runtime.postDispatchObserver?(request, result)
  }

  private static func nativeMenuShortcutKey(for key: String) -> NativeMenuShortcutDescriptor.Key? {
    switch ShortcutKeyName.canonicalKey(for: key) {
    case ShortcutKeyName.leftArrow:
      return .leftArrow
    case ShortcutKeyName.rightArrow:
      return .rightArrow
    case ShortcutKeyName.upArrow:
      return .upArrow
    case ShortcutKeyName.downArrow:
      return .downArrow
    case ShortcutKeyName.tab:
      return .tab
    case ShortcutKeyName.returnKey:
      return .returnKey
    case ShortcutKeyName.escape:
      return .escape
    case ShortcutKeyName.backspace, ShortcutKeyName.delete:
      return .delete
    case ShortcutKeyName.space:
      return .space
    case let character where character.count == 1:
      guard let first = character.first else {
        return nil
      }
      return NativeMenuShortcutDescriptor.Key.character(first)
    default:
      return nil
    }
  }

  fileprivate func isViewMenuActionAvailable(
    _ actionID: ActionID,
    availabilityRevision: Int
  ) -> Bool {
    _ = availabilityRevision
    guard let runtime else {
      return false
    }
    let context = AppShellRouteContextProvider.currentActionContext()
    let request = Self.viewMenuActionRequest(for: actionID, context: context)
    return runtime.actionDispatcher.canDispatch(request, context: context)
  }

  static func viewMenuActionRequest(
    for actionID: ActionID,
    context: ActionContextSnapshot
  ) -> ActionRequest {
    guard actionID.rawValue.hasPrefix("pane.") else {
      return ActionRequest(id: actionID)
    }

    var payload: [String: ActionPayload] = [:]
    if let tabID = context.workspaceTab?.id {
      payload["workspace_tab_id"] = .string(tabID.rawValue)
    }
    if let paneID = context.focusedPane?.id {
      payload["pane_id"] = .string(paneID.rawValue)
    }
    if actionID == "pane.rename" {
      payload["title"] = .string(context.focusedPane?.title ?? "")
    }
    return ActionRequest(id: actionID, payload: payload)
  }

  fileprivate func paneRenameRequest(context: ActionContextSnapshot) -> ActionRequest? {
    guard let pane = context.focusedPane else {
      return nil
    }
    let alert = NSAlert()
    alert.messageText = "Rename Pane"
    alert.informativeText = "Enter a pane title."
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(string: pane.title)
    field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = field
    guard alert.runModal() == .alertFirstButtonReturn else {
      return nil
    }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else {
      return nil
    }
    var payload: [String: ActionPayload] = [
      "pane_id": .string(pane.id.rawValue),
      "title": .string(title),
    ]
    if let tabID = context.workspaceTab?.id {
      payload["workspace_tab_id"] = .string(tabID.rawValue)
    }
    return ActionRequest(id: "pane.rename", payload: payload)
  }

  static func menuShortcutSuffix(
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> String? {
    guard let shortcutMap else {
      return nil
    }
    guard let shortcut = shortcutMap.primaryShortcut(for: actionID)?.shortcut else {
      return nil
    }
    return displayLabel(for: shortcut)
  }

  static func menuTitle(
    _ title: String,
    for actionID: ActionID,
    shortcutMap: EffectiveShortcutMap?
  ) -> String {
    title
  }

  static func displayLabel(for shortcut: Shortcut) -> String {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return shortcut.normalized
    }

    let rankedModifiers = components.modifiers.enumerated().map {
      (index, modifier) -> (
        index: Int,
        modifier: String,
        rank: Int
      ) in
      (index: index, modifier: modifier, rank: Self.modifierDisplayRank(modifier))
    }.sorted {
      if $0.rank != $1.rank {
        return $0.rank < $1.rank
      }
      return $0.index < $1.index
    }

    let modifiers = rankedModifiers.map(\.modifier).map { modifier in
      switch modifier {
      case ShortcutModifierName.command:
        "⌘"
      case ShortcutModifierName.control:
        "⌃"
      case ShortcutModifierName.option:
        "⌥"
      case ShortcutModifierName.shift:
        "⇧"
      default:
        modifier
      }
    }.joined()

    let key: String
    switch components.key {
    case ShortcutKeyName.leftArrow:
      key = "←"
    case ShortcutKeyName.rightArrow:
      key = "→"
    case ShortcutKeyName.upArrow:
      key = "↑"
    case ShortcutKeyName.downArrow:
      key = "↓"
    case ShortcutKeyName.returnKey:
      key = "↩"
    case ShortcutKeyName.tab:
      key = "⇥"
    default:
      key = components.key.uppercased()
    }

    return modifiers + key
  }

  private static func modifierDisplayRank(_ modifier: String) -> Int {
    switch modifier {
    case ShortcutModifierName.control:
      0
    case ShortcutModifierName.option:
      1
    case ShortcutModifierName.shift:
      2
    case ShortcutModifierName.command:
      3
    default:
      4
    }
  }
}
