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
      removeSelectionObservers(for: windowID)
      return
    }

    if windowsByTabID[tabID]?.window === window {
      windowsByTabID.removeValue(forKey: tabID)
    }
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
    window.makeKeyAndOrderFront(nil)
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

private func workspaceTabID(from request: ActionRequest) -> WorkspaceTabID? {
  guard case .string(let id)? = request.payload["workspace_tab_id"] else {
    return nil
  }
  return WorkspaceTabID(id)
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
    }
    if request.id == "workspace_tab.select",
      case .succeeded = result,
      let tabID = workspaceTabID(from: request)
    {
      nativeWindowCoordinator.selectNativeWindow(for: tabID)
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
          as? PaneLayoutLifecycleRecording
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
      let currentActionContext = {
        if let activeWindow = NSApp.keyWindow ?? NSApp.mainWindow,
          let tabID = nativeWindowCoordinator.tabID(for: activeWindow)
        {
          return workspaceTabActionContextProjection?.actionContext(
            tabID: tabID,
            focusedWindowID: String(activeWindow.windowNumber)
          ) ?? runtime?.currentActionContext(focusedWindowID: String(activeWindow.windowNumber))
            ?? ActionContextSnapshot()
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
          from: currentActionContext(),
          fallback: WindowAppearancePlan.default.title
        )
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        AppShellRouteContextProvider.currentActionContext = currentActionContext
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
          }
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
      }
      InspectorCommands()
    }
  }
}

extension IbudoApp {
  fileprivate var commandPaletteMenuButton: some View {
    Button("Command Palette") {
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
    .keyboardShortcut("p", modifiers: [.command])
  }
}
