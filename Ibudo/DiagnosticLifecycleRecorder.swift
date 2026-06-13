import Foundation
import IbudoAppShell
import IbudoDiagnostics
import OSLog

private let diagnosticLifecycleLogger = Logger(subsystem: "com.ibudo.app", category: "lifecycle")

final class DiagnosticLifecycleRecorder: AppLifecycleRecording, @unchecked Sendable {
  private let traceRecorder: RuntimeTraceRecorder?

  init(traceRecorder: RuntimeTraceRecorder?) {
    self.traceRecorder = traceRecorder
  }

  func record(_ event: LifecycleEvent) {
    diagnosticLifecycleLogger.info("\(event.message, privacy: .public)")
    guard let traceRecorder else { return }
    let span = traceRecorder.startSpan(
      name: traceName(for: event),
      category: .startup,
      attributes: ["lifecycle.message": .string(event.message)]
    )
    span.finish(status: status(for: event))
  }

  private func traceName(for event: LifecycleEvent) -> String {
    switch event {
    case .configurationBootstrapLoaded, .configurationBootstrapWarning:
      "lifecycle.configuration.bootstrap.loaded"
    case .storageBootstrapOpened, .storageBootstrapRecovered, .storageBootstrapFailed:
      "lifecycle.storage.bootstrap"
    case .appDidFinishLaunching:
      "lifecycle.app.did_finish_launching"
    case .mainWindowDidClose:
      "lifecycle.window.main.did_close"
    case .appWillTerminate:
      "lifecycle.app.will_terminate"
    case .info:
      "lifecycle.info"
    case .warning:
      "lifecycle.warning"
    }
  }

  private func status(for event: LifecycleEvent) -> RuntimeTraceStatus {
    switch event {
    case .storageBootstrapFailed:
      .failed
    default:
      .succeeded
    }
  }
}
