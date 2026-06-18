import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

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
      ?? RuntimeTraceFileWriter(
        traceURL: runtimeTraceURL()
      )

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
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(
      pathResolver: databasePathResolver()
    ),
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
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(
      pathResolver: databasePathResolver()
    ),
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

  static func runtimeTraceURL(bundle: Bundle = .main) -> URL {
    DiagnosticsPathResolver(storageNamespace: storageNamespace(bundle: bundle)).runtimeTraceURL
  }

  static func databasePathResolver(bundle: Bundle = .main) -> DatabasePathResolver {
    .production(storageNamespace: storageNamespace(bundle: bundle))
  }

  private static func storageNamespace(bundle: Bundle = .main) -> String {
    AppStorageNamespace.resolve(from: bundle.infoDictionary)
  }
}
