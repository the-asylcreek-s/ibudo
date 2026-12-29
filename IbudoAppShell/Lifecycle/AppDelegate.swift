import AppKit
import Carbon

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let imagePasteNotifications: ImagePasteNotificationService?
  private let recorder: AppLifecycleRecording
  private let shouldActivateApplication: () -> Bool
  private let activateApplication: () -> Void
  private let configureMainMenu: @MainActor () -> Void
  private let replyToApplicationShouldTerminate: @MainActor (Bool) -> Void
  private var mainWindowObservationTokens: [NSObjectProtocol] = []
  private var terminationWaitTask: Task<Void, Never>?
  private var pendingFileURLs: [URL] = []
  /// Set before `onOpenFiles`, which delivers what is already waiting.
  public var onUnreadableFiles: (([URL]) -> Void)?
  public var onOpenFiles: (([URL]) -> Void)? {
    didSet { deliverPendingFiles() }
  }
  public var onApplicationWillFinishLaunching: (() -> Void)?
  public var onApplicationDidFinishLaunching: (() -> Void)?
  public var onApplicationShouldTerminate: (() -> Task<Bool, Never>)?
  public var onMainWindowMetadataChanged: ((NSWindow) -> Void)?

  public override convenience init() {
    self.init(recorder: AppLifecycleLogger.shared)
  }

  init(
    recorder: AppLifecycleRecording,
    shouldActivateApplication: @escaping () -> Bool = { !AppRuntimeEnvironment.isRunningTests },
    activateApplication: @escaping () -> Void = { NSApp.setActivationPolicy(.regular) },
    configureMainMenu: @MainActor @escaping () -> Void = { NativeMainMenuPolicy.removeFileMenu() },
    replyToApplicationShouldTerminate: @MainActor @escaping (Bool) -> Void = {
      NSApp.reply(toApplicationShouldTerminate: $0)
    }
  ) {
    self.imagePasteNotifications = shouldActivateApplication() ? .shared : nil
    self.recorder = recorder
    self.shouldActivateApplication = shouldActivateApplication
    self.activateApplication = activateApplication
    self.configureMainMenu = configureMainMenu
    self.replyToApplicationShouldTerminate = replyToApplicationShouldTerminate
    super.init()
    imagePasteNotifications?.install()
  }

  @objc private func handleOpenDocuments(
    _ event: NSAppleEventDescriptor, reply _: NSAppleEventDescriptor
  ) {
    guard
      let files = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)),
      files.numberOfItems > 0
    else { return }
    let urls = (1...files.numberOfItems).compactMap { files.atIndex($0)?.fileURLValue }
    application(NSApp, open: urls)
  }

  public func applicationWillFinishLaunching(_ notification: Notification) {
    onApplicationWillFinishLaunching?()
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    recorder.record(.appDidFinishLaunching)
    configureMainMenu()
    Task { @MainActor [configureMainMenu] in
      configureMainMenu()
    }
    if shouldActivateApplication() {
      // SwiftUI uses the initial document event to create the first window. Handle
      // later document events directly to keep them in the existing workspace.
      NSAppleEventManager.shared().setEventHandler(
        self, andSelector: #selector(handleOpenDocuments(_:reply:)),
        forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments)
      )
      activateApplication()
    }
    onApplicationDidFinishLaunching?()
  }

  public func applicationWillTerminate(_ notification: Notification) {
    recorder.record(.appWillTerminate)
  }

  public func application(_ application: NSApplication, open urls: [URL]) {
    pendingFileURLs.append(contentsOf: urls)
    deliverPendingFiles()
  }

  private func deliverPendingFiles() {
    guard let onOpenFiles, !pendingFileURLs.isEmpty else { return }
    let urls = pendingFileURLs
    pendingFileURLs.removeAll()
    let files = urls.compactMap { url -> URL? in
      guard url.isFileURL, [nil, "", "localhost"].contains(url.host) else { return nil }
      let resolved = url.resolvingSymlinksInPath()
      guard
        (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
        FileManager.default.isReadableFile(atPath: resolved.path)
      else { return nil }
      return resolved
    }
    if !files.isEmpty {
      onOpenFiles(files)
    }
    let unreadable = urls.filter { $0.isFileURL && !files.contains($0.resolvingSymlinksInPath()) }
    if !unreadable.isEmpty { onUnreadableFiles?(unreadable) }
  }

  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let onApplicationShouldTerminate else { return .terminateNow }
    guard terminationWaitTask == nil else { return .terminateLater }
    let operation = onApplicationShouldTerminate()
    terminationWaitTask = Task { @MainActor [weak self] in
      let shouldTerminate = await operation.value
      guard let self else { return }
      replyToApplicationShouldTerminate(shouldTerminate)
      if !shouldTerminate {
        terminationWaitTask = nil
      }
    }
    return .terminateLater
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  public func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    // The popup counts as a visible window, so with nothing else open the main one still returns.
    let shown = sender.windows.filter(\.isVisible)
    let onlyPopup = !shown.isEmpty && shown.allSatisfy { $0 is PanePopupPanel }
    let visible = flag && !onlyPopup
    if !visible {
      let restoredMainWindow = restoreMainWindow(from: sender.windows)
      if restoredMainWindow {
        sender.activate()
      }
      return shouldLetSystemHandleReopen(
        hasVisibleWindows: visible,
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
    removeMainWindowObservers()
    window.delegate = self
    let names: [Notification.Name] = [
      NSWindow.didMoveNotification,
      NSWindow.didResizeNotification,
      NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification,
      NSWindow.didEnterFullScreenNotification,
      NSWindow.didExitFullScreenNotification,
    ]
    mainWindowObservationTokens = names.map { name in
      NotificationCenter.default.addObserver(
        forName: name,
        object: window,
        queue: .main
      ) { [weak self] notification in
        guard let window = notification.object as? NSWindow else {
          return
        }
        MainActor.assumeIsolated {
          self?.onMainWindowMetadataChanged?(window)
        }
      }
    }
  }

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    recorder.record(.mainWindowDidClose)
    return false
  }

  private func removeMainWindowObservers() {
    mainWindowObservationTokens.forEach(NotificationCenter.default.removeObserver)
    mainWindowObservationTokens = []
  }

  @discardableResult
  public func restoreMainWindow(from windows: [NSWindow]) -> Bool {
    guard
      let window = windows.first(where: {
        ($0.canBecomeMain || $0.canBecomeKey) && !($0 is PanePopupPanel)
          && !($0 is FloatingPanePanel)
      })
    else {
      return false
    }

    if window.isMiniaturized {
      window.deminiaturize(nil)
    }

    window.makeKeyAndOrderFront(nil)
    return true
  }
}

enum NativeMainMenuPolicy {
  @MainActor
  @discardableResult
  static func removeFileMenu(from menu: NSMenu? = NSApp.mainMenu) -> Bool {
    guard
      let menu,
      let item = menu.items.first(where: { $0.title == "File" })
    else {
      return false
    }

    menu.removeItem(item)
    return true
  }
}

enum AppRuntimeEnvironment {
  static var isRunningTests: Bool {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || NSClassFromString("XCTestCase") != nil
  }
}
