@testable import GhosttyTerminal
import Foundation
import GhosttyKit
import Testing
#if canImport(AppKit) && !canImport(UIKit)
    import AppKit
#endif

@MainActor
struct TerminalLifecycleTests {
    @Test
    func `failed surface creation does not retain bridge`() {
        let controller = TerminalController()
        let bridge = TerminalCallbackBridge()

        let surface = controller.createSurface(
            bridge: bridge,
            configuration: .init()
        ) { _ in }

        #expect(surface == nil)
        #expect(controller.retainedBridgeCount == 0)
    }

    @Test
    func `switching controllers removes bridge from old controller`() {
        let oldController = TerminalController()
        let newController = TerminalController()
        let coordinator = TerminalSurfaceCoordinator()

        coordinator.isAttached = { false }
        oldController.retain(coordinator.bridge)
        #expect(oldController.retainedBridgeCount == 1)

        coordinator.controller = oldController
        #expect(oldController.retainedBridgeCount == 0)

        oldController.retain(coordinator.bridge)
        #expect(oldController.retainedBridgeCount == 1)

        coordinator.controller = newController

        #expect(oldController.retainedBridgeCount == 0)
        #expect(newController.retainedBridgeCount == 0)
    }

    @Test
    func `free surface removes retained bridge`() {
        let controller = TerminalController()
        let coordinator = TerminalSurfaceCoordinator()

        coordinator.isAttached = { false }
        coordinator.controller = controller

        controller.retain(coordinator.bridge)
        #expect(controller.retainedBridgeCount == 1)

        coordinator.freeSurface()

        #expect(controller.retainedBridgeCount == 0)
    }

    @Test
    func `surface teardown cancels pending paste requests exactly once`() {
        let coordinator = TerminalSurfaceCoordinator()
        let bridge = coordinator.bridge
        var cancellations = 0
        let requestIDs = (0 ..< 2).map { _ in
            bridge.trackClipboardRequest { text, confirmed in
                #expect(text.isEmpty)
                #expect(!confirmed)
                cancellations += 1
            }
        }
        #expect(requestIDs.allSatisfy { bridge.hasClipboardRequest($0) })

        coordinator.freeSurface()

        #expect(cancellations == 2)
        for id in requestIDs {
            #expect(!bridge.hasClipboardRequest(id))
            bridge.completeClipboardRequest(id, text: "stale paste", confirmed: true)
        }
        coordinator.freeSurface()
        #expect(cancellations == 2)
    }

    @Test
    func `main thread wakeup waits for the calling Ghostty operation to return`() async {
        let controller = TerminalController()
        var insideGhosttyCall = true
        var wakeups = 0
        controller.shouldProcessWakeup = {
            #expect(!insideGhosttyCall, "Re-entering Ghostty can deadlock drawing and selection autoscroll")
            wakeups += 1
            return false
        }

        terminalControllerWakeupCallback(userdata: Unmanaged.passUnretained(controller).toOpaque())
        #expect(wakeups == 0)
        insideGhosttyCall = false

        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
        #expect(wakeups == 1)
        withExtendedLifetime(controller) {}
    }

    @Test
    func `suspended wakeup does not schedule render`() {
        let controller = TerminalController()
        var wakeups = 0

        controller.shouldProcessWakeup = { false }
        controller.onWakeup = {
            wakeups += 1
        }

        controller.handleWakeup()

        #expect(wakeups == 0)
    }

    @Test
    func `child exit action reaches child exit delegate`() {
        let delegate = ChildExitDelegate()
        let bridge = TerminalCallbackBridge(delegate: delegate)
        var payload = ghostty_action_u()
        payload.child_exited = ghostty_surface_message_childexited_s(
            exit_code: 42,
            timetime_ms: 320
        )

        bridge.handleAction(
            ghostty_action_s(
                tag: GHOSTTY_ACTION_SHOW_CHILD_EXITED,
                action: payload
            )
        )

        #expect(delegate.exitCode == 42)
        #expect(delegate.runtimeMilliseconds == 320)
    }

    @Test
    func `application active state controls immediate ticks`() async {
        let coordinator = TerminalSurfaceCoordinator()
        var renders = 0

        coordinator.isAttached = { true }
        coordinator.onPostRender = {
            renders += 1
        }

        coordinator.setApplicationActive(false)
        coordinator.requestImmediateTick()
        await Task.yield()

        #expect(renders == 0)

        coordinator.setApplicationActive(true)
        await Task.yield()

        #expect(renders == 1)
    }

    #if canImport(AppKit) && !canImport(UIKit)
        @Test
        func `focused AppKit view replays focus when surface is created`() async {
            let originalEnabled = TerminalDebugLog.isEnabled
            let originalCategories = TerminalDebugLog.categories
            let originalSink = TerminalDebugLog.sink
            let messages = LockedDebugMessages()
            TerminalDebugLog.sink = { message in
                messages.append(message)
            }
            TerminalDebugLog.enable(.lifecycle)
            defer {
                TerminalDebugLog.sink = originalSink
                TerminalDebugLog.categories = originalCategories
                TerminalDebugLog.isEnabled = originalEnabled
            }

            let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
            let view = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
            view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
            view.controller = TerminalController()

            _ = view.becomeFirstResponder()

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            defer {
                window.contentView = NSView(frame: .zero)
                view.controller = nil
            }
            window.contentView = view
            await Task.yield()

            #expect(messages.contains("surface rebuild succeeded"))
            #expect(messages.contains("surface focus=true"))
        }
    #endif
}

@MainActor
private final class ChildExitDelegate: TerminalSurfaceChildExitDelegate {
    var exitCode: UInt32?
    var runtimeMilliseconds: UInt64?

    func terminalDidReceiveChildExit(exitCode: UInt32, runtimeMilliseconds: UInt64) {
        self.exitCode = exitCode
        self.runtimeMilliseconds = runtimeMilliseconds
    }
}

private final class LockedDebugMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func append(_ message: String) {
        lock.lock()
        messages.append(message)
        lock.unlock()
    }

    func contains(_ text: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return messages.contains { $0.contains(text) }
    }
}
