import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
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

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()
  @MainActor private let runtime: IbudoRuntime?
  @MainActor private let lifecycleRecorder: DiagnosticLifecycleRecorder
  @State private var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?

  init() {
    let diagnosticsRuntime = AppDiagnosticsBootstrap.runtime()
    let runtimeTraceRecorder = diagnosticsRuntime.traceRecorder
    lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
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
      var workspaceTabActionContextProjection: WorkspaceTabActionContextProjection?
      let initializedRuntime = try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: storage.database,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityStore,
        postDispatchObserver: { request, _ in
          guard request.id.rawValue.hasPrefix("workspace_tab.") else {
            return
          }
          workspaceTabActionContextProjection?.refresh()
        },
        recorder: lifecycleRecorder
      )
      workspaceTabActionContextProjection = WorkspaceTabActionContextProjection(
        workspaceTabStore: initializedRuntime.workspaceTabStore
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
      let workspaceTabModel =
        workspaceTabActionContextProjection?.model
        ?? runtime?.workspaceTabStore.workspaceTabStripModel()
        ?? .placeholder
      let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult = { request in
        guard let runtime else {
          return .unavailable(
            ActionUnavailable(
              reason: "Workspace tab action dispatcher unavailable.",
              diagnosticCode: "workspace_tab_dispatch_unavailable"
            ))
        }
        return workspaceTabActionContextProjection?.dispatchWorkspaceTabAction(
          request,
          focusedWindowID: "main-window"
        ) { request, context in
          runtime.actionDispatcher.dispatch(request, context: context)
        }
          ?? runtime.actionDispatcher.dispatch(
            request,
            context: runtime.currentActionContext(focusedWindowID: "main-window")
          )
      }

      MainWindowView(
        commandPaletteController: runtime?.commandPaletteController,
        workspaceTabModel: workspaceTabModel,
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        currentActionContext: {
          workspaceTabActionContextProjection?.actionContext(
            focusedWindowID: "main-window"
          ) ?? runtime?.currentActionContext(focusedWindowID: "main-window")
            ?? ActionContextSnapshot()
        }
      ) { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        let commandPaletteController = runtime?.commandPaletteController
        AppShellRouteContextProvider.isCommandPaletteOpen = {
          commandPaletteController?.isOpen == true
        }
        AppShellRouteContextProvider.currentActionContext = {
          workspaceTabActionContextProjection?.actionContext(
            focusedWindowID: "main-window"
          ) ?? runtime?.currentActionContext(focusedWindowID: "main-window")
            ?? ActionContextSnapshot()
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
          }
        )
      }
    }
    .windowStyle(HiddenTitleBarWindowStyle())
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .printItem) {}
      CommandGroup(replacing: .newItem) {}
      CommandGroup(after: .toolbar) {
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
      InspectorCommands()
    }
  }
}
