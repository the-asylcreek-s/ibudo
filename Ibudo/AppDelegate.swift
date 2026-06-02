import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let recorder: AppLifecycleRecording

    override convenience init() {
        self.init(recorder: AppLifecycleLogger.shared)
    }

    init(recorder: AppLifecycleRecording) {
        self.recorder = recorder
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        recorder.record(.appDidFinishLaunching)
        NSApp.setActivationPolicy(.regular)
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.record(.appWillTerminate)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            restoreMainWindow(from: sender.windows)
            sender.activate()
            return false
        }

        return true
    }

    func observeMainWindow(_ window: NSWindow) {
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        recorder.record(.mainWindowDidClose)
        return false
    }

    @discardableResult
    func restoreMainWindow(from windows: [NSWindow]) -> Bool {
        guard let window = windows.first(where: { $0.canBecomeMain || $0.canBecomeKey }) else {
            return false
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }

        window.makeKeyAndOrderFront(nil)
        return true
    }
}
