import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoServices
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

  static func sshCredentialDiagnosticsSink(
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> SSHCredentialDiagnostics.Sink {
    { metadata in
      let operation = boundedCredentialOperation(metadata["operation"])
      let outcome = boundedCredentialOutcome(metadata["outcome"])
      let span = runtimeTraceRecorder.startSpan(
        name: "ssh.credential.operation",
        category: .diagnostics,
        attributes: [
          "operation": .string(operation),
          "outcome": .string(outcome),
          "duration_ms": .number(boundedNumber(metadata["duration_ms"], maximum: 86_400_000)),
          "purpose_count": .number(boundedNumber(metadata["purpose_count"], maximum: 3)),
          "cleanup_count": .number(boundedNumber(metadata["cleanup_count"], maximum: 3)),
        ])
      let boundedOutcome = SSHCredentialOutcome(rawValue: outcome)
      span.finish(
        status: boundedOutcome == .saved || boundedOutcome == .preserved
          ? .succeeded : .failed)
    }
  }

  static func sshSecretInsertionDiagnosticsSink(
    writer: RuntimeTraceFileWriter?
  ) -> SSHSecretInsertionDiagnostics.Sink {
    { fields in
      guard let writer else { return }
      let outcome = fields["outcome"].flatMap(SSHSecretInsertionOutcome.init(rawValue:))
      let duration = fields["duration_bucket"].flatMap(
        SSHSecretInsertionDurationBucket.init(rawValue:))
      guard let outcome, let duration else { return }
      var record = [
        "operation_family": "ssh_secret_insertion",
        "outcome": outcome.rawValue,
        "duration_bucket": duration.rawValue,
      ]
      if outcome == .deliveryFailed {
        record["delivery_may_be_partial"] =
          fields["delivery_may_be_partial"] == "true"
          ? "true" : "false"
      }
      let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
      writer.enqueue(String(decoding: data, as: UTF8.self))
    }
  }

  static func bootstrapConfiguration(
    bootstrapper: ConfigurationBootstrapper = DebugSettingsEnvironment.configurationBootstrapper(),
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
    bootstrapper: ConfigurationBootstrapper = DebugSettingsEnvironment.configurationBootstrapper(),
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
  ) throws -> DatabaseBootstrapResult {
    try bootstrapStorageWithTrace(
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
    runtimeTraceRecorder: RuntimeTraceRecorder,
    deferSummaryToOwner: Bool = false
  ) throws -> TracedStorageBootstrap {
    let span = runtimeTraceRecorder.startSpan(name: "startup.storage", category: .startup)
    do {
      let storage = try StorageLaunchBootstrap.bootstrap(
        bootstrapper: bootstrapper, recorder: recorder, deferSummaryToOwner: deferSummaryToOwner)
      span.finish(status: .succeeded)
      return TracedStorageBootstrap(result: storage, traceContext: span.context)
    } catch {
      span.finish(status: .failed)
      throw error
    }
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
    if let root = DebugSettingsEnvironment.root() {
      return root.appendingPathComponent("runtime-trace.ndjson")
    }
    return DiagnosticsPathResolver(storageNamespace: storageNamespace(bundle: bundle))
      .runtimeTraceURL
  }

  static func databasePathResolver(
    bundle: Bundle = .main,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> DatabasePathResolver {
    if let root = DebugSettingsEnvironment.root(environment: environment) {
      return .testing(
        databaseURL: root.appendingPathComponent(DatabasePathResolver.hostDatabaseFileName))
    }
    #if DEBUG
    if environment["IBUDO_SSH_CREDENTIAL_PROTECTED_ADD"] == "1" {
      guard
        let rootPath = environment["IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT"],
        !rootPath.isEmpty
      else {
        preconditionFailure("SSH credential acceptance storage root is required")
      }
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        .standardizedFileURL.resolvingSymlinksInPath()
      let temporaryURL = FileManager.default.temporaryDirectory
        .standardizedFileURL.resolvingSymlinksInPath()
      guard
        rootURL.deletingLastPathComponent() == temporaryURL,
        rootURL.lastPathComponent.hasPrefix("ibudo-ssh-credential-acceptance.")
      else {
        preconditionFailure("SSH credential acceptance storage root is invalid")
      }
      return .testing(
        databaseURL:
          rootURL
          .appendingPathComponent(DatabasePathResolver.hostDatabaseFileName, isDirectory: false))
    }
    #endif
    return .production(storageNamespace: storageNamespace(bundle: bundle))
  }

  private static func storageNamespace(bundle: Bundle = .main) -> String {
    AppStorageNamespace.resolve(from: bundle.infoDictionary)
  }

  private static func boundedCredentialOperation(_ value: String?) -> String {
    let allowed = Set([
      "save", "delete_purpose", "delete_profile", "repair_pending_deletions",
    ])
    return value.flatMap { allowed.contains($0) ? $0 : nil } ?? "unknown"
  }

  private static func boundedCredentialOutcome(_ value: String?) -> String {
    value.flatMap(SSHCredentialOutcome.init(rawValue:))?.rawValue ?? "failed"
  }

  private static func boundedNumber(_ value: String?, maximum: Int) -> Double {
    Double(min(max(Int(value ?? "") ?? 0, 0), maximum))
  }
}
