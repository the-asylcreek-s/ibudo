import Foundation
import OSLog

enum LifecycleEvent: Equatable, Sendable {
    case appDidFinishLaunching
    case mainWindowDidClose
    case appWillTerminate
    case warning(String)

    var message: String {
        switch self {
        case .appDidFinishLaunching:
            "app.did_finish_launching"
        case .mainWindowDidClose:
            "window.main.did_close"
        case .appWillTerminate:
            "app.will_terminate"
        case let .warning(message):
            "warning.\(message)"
        }
    }
}

protocol AppLifecycleRecording: AnyObject {
    func record(_ event: LifecycleEvent)
}

final class AppLifecycleLogger: AppLifecycleRecording, @unchecked Sendable {
    static let shared = AppLifecycleLogger()

    private let logger = Logger(subsystem: "com.ibudo.app", category: "lifecycle")

    func record(_ event: LifecycleEvent) {
        logger.info("\(event.message, privacy: .public)")
    }
}

final class InMemoryLifecycleRecorder: AppLifecycleRecording {
    private(set) var events: [LifecycleEvent] = []

    func record(_ event: LifecycleEvent) {
        events.append(event)
    }
}
