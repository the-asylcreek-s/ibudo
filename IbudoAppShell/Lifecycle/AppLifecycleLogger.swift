import Foundation
import OSLog

public enum LifecycleEvent: Equatable, Sendable {
  case appDidFinishLaunching
  case mainWindowDidClose
  case appWillTerminate
  case configurationBootstrapLoaded(String)
  case configurationBootstrapWarning(String)
  case storageBootstrapOpened(String)
  case storageBootstrapRecovered(String)
  case storageBootstrapFailed(String)
  case info(String)
  case warning(String)

  public var message: String {
    switch self {
    case .appDidFinishLaunching:
      "app.did_finish_launching"
    case .mainWindowDidClose:
      "window.main.did_close"
    case .appWillTerminate:
      "app.will_terminate"
    case .configurationBootstrapLoaded(let message):
      "configuration.bootstrap.loaded.\(message)"
    case .configurationBootstrapWarning(let message):
      "configuration.bootstrap.warning.\(message)"
    case .storageBootstrapOpened(let message):
      "storage.bootstrap.opened.\(message)"
    case .storageBootstrapRecovered(let message):
      "storage.bootstrap.recovered.\(message)"
    case .storageBootstrapFailed(let message):
      "storage.bootstrap.failed.\(message)"
    case .info(let message):
      "info.\(message)"
    case .warning(let message):
      "warning.\(message)"
    }
  }
}

public protocol AppLifecycleRecording: AnyObject {
  func record(_ event: LifecycleEvent)
}

public final class AppLifecycleLogger: AppLifecycleRecording, @unchecked Sendable {
  public static let shared = AppLifecycleLogger()

  private let logger = Logger(subsystem: "com.ibudo.app", category: "lifecycle")

  public func record(_ event: LifecycleEvent) {
    logger.info("\(event.message, privacy: .public)")
  }
}

final class InMemoryLifecycleRecorder: AppLifecycleRecording {
  private(set) var events: [LifecycleEvent] = []

  func record(_ event: LifecycleEvent) {
    events.append(event)
  }
}
