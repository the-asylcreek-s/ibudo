import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let recorder: AppLifecycleRecording
  private let shouldActivateApplication: () -> Bool
  private let activateApplication: () -> Void

  public override convenience init() {
    self.init(recorder: AppLifecycleLogger.shared)
  }

  init(
    recorder: AppLifecycleRecording,
    shouldActivateApplication: @escaping () -> Bool = { !AppRuntimeEnvironment.isRunningTests },
    activateApplication: @escaping () -> Void = { NSApp.setActivationPolicy(.regular) }
  ) {
    self.recorder = recorder
    self.shouldActivateApplication = shouldActivateApplication
    self.activateApplication = activateApplication
    super.init()
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    recorder.record(.appDidFinishLaunching)
    if shouldActivateApplication() {
      activateApplication()
    }
  }

  public func applicationWillTerminate(_ notification: Notification) {
    recorder.record(.appWillTerminate)
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  public func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      let restoredMainWindow = restoreMainWindow(from: sender.windows)
      if restoredMainWindow {
        sender.activate()
      }
      return shouldLetSystemHandleReopen(
        hasVisibleWindows: flag,
        restoredMainWindow: restoredMainWindow
      )
    }

    return shouldLetSystemHandleReopen(
      hasVisibleWindows: flag,
      restoredMainWindow: false
    )
  }

  func shouldLetSystemHandleReopen(
    hasVisibleWindows: Bool,
    restoredMainWindow: Bool
  ) -> Bool {
    hasVisibleWindows || !restoredMainWindow
  }

  public func observeMainWindow(_ window: NSWindow) {
    window.delegate = self
  }

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    recorder.record(.mainWindowDidClose)
    return false
  }

  @discardableResult
  public func restoreMainWindow(from windows: [NSWindow]) -> Bool {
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

enum AppRuntimeEnvironment {
  static var isRunningTests: Bool {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || NSClassFromString("XCTestCase") != nil
  }
}
