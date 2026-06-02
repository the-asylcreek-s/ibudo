import Foundation
import OSLog

public enum LifecycleEvent: Equatable, Sendable {
  case appDidFinishLaunching
  case mainWindowDidClose
  case appWillTerminate
  case warning(String)

  public var message: String {
    switch self {
    case .appDidFinishLaunching:
      "app.did_finish_launching"
    case .mainWindowDidClose:
      "window.main.did_close"
    case .appWillTerminate:
      "app.will_terminate"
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
