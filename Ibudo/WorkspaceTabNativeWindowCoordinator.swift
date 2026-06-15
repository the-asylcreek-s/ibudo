import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
final class NativeWorkspaceTabCreateDispatcher {
  var dispatch: (() -> Void)?

  func requestCreate() {
    dispatch?()
  }
}

@MainActor
private final class WeakWindowReference {
  weak var window: NSWindow?

  init(_ window: NSWindow) {
    self.window = window
  }
}

@MainActor
final class WorkspaceTabNativeWindowCoordinator {
  var onWindowSelectionObserved: ((NSWindow) -> Void)?

  private let recorder: AppLifecycleRecording
  private let isWindowSelected: (NSWindow) -> Bool
  private var tabIDsByWindow: [ObjectIdentifier: WorkspaceTabID] = [:]
  private var windowsByTabID: [WorkspaceTabID: WeakWindowReference] = [:]
  private var selectionObserversByWindow: [ObjectIdentifier: [NSObjectProtocol]] = [:]
  private var programmaticSelectionsByWindow: [ObjectIdentifier: WorkspaceTabID] = [:]

  init(
    recorder: AppLifecycleRecording,
    isWindowSelected: @escaping (NSWindow) -> Bool = { $0.isKeyWindow || $0.isMainWindow }
  ) {
    self.recorder = recorder
    self.isWindowSelected = isWindowSelected
  }

  func register(_ window: NSWindow, tabID: WorkspaceTabID) {
    let windowID = ObjectIdentifier(window)
    if tabIDsByWindow[windowID] == tabID {
      installSelectionObservers(for: window, windowID: windowID)
      return
    }
    tabIDsByWindow[windowID] = tabID
    windowsByTabID[tabID] = WeakWindowReference(window)
    recorder.record(.info("native_tab_window_registered"))
    installSelectionObservers(for: window, windowID: windowID)
  }

  func unregister(_ window: NSWindow) {
    let windowID = ObjectIdentifier(window)
    guard let tabID = tabIDsByWindow.removeValue(forKey: windowID) else {
      programmaticSelectionsByWindow.removeValue(forKey: windowID)
      removeSelectionObservers(for: windowID)
      return
    }

    if windowsByTabID[tabID]?.window === window {
      windowsByTabID.removeValue(forKey: tabID)
    }
    programmaticSelectionsByWindow.removeValue(forKey: windowID)
    removeSelectionObservers(for: windowID)
    recorder.record(.info("native_tab_window_unregistered"))
  }

  func tabID(for window: NSWindow) -> WorkspaceTabID? {
    tabIDsByWindow[ObjectIdentifier(window)]
  }

  func window(for tabID: WorkspaceTabID) -> NSWindow? {
    windowsByTabID[tabID]?.window
  }

  func selectNativeWindow(for tabID: WorkspaceTabID) {
    guard let window = window(for: tabID) else {
      recorder.record(.warning("native_tab_selection_missing_window"))
      return
    }

    guard !isWindowSelected(window) else {
      programmaticSelectionsByWindow.removeValue(forKey: ObjectIdentifier(window))
      recorder.record(.info("native_tab_window_selection_already_current"))
      return
    }

    recorder.record(.info("native_tab_window_selection_requested"))
    programmaticSelectionsByWindow[ObjectIdentifier(window)] = tabID
    window.makeKeyAndOrderFront(nil)
  }

  func syncSelection(
    after request: ActionRequest,
    result: ActionDispatchResult,
    model: WorkspaceTabStripModel
  ) {
    guard case .succeeded = result else {
      return
    }
    guard Self.shouldSyncNativeSelection(after: request.id) else {
      return
    }

    selectNativeWindow(for: model.selectedTabID)
  }

  func selectionRequest(
    for window: NSWindow,
    currentSelectedTabID: WorkspaceTabID?
  ) -> ActionRequest? {
    guard let tabID = tabID(for: window) else {
      recorder.record(.warning("native_tab_selection_missing_mapping"))
      return nil
    }

    recorder.record(.info("native_tab_selection_observed"))
    let windowID = ObjectIdentifier(window)

    if programmaticSelectionsByWindow[windowID] == tabID {
      programmaticSelectionsByWindow.removeValue(forKey: windowID)
      recorder.record(.info("native_tab_selection_programmatic"))
      return nil
    }

    guard currentSelectedTabID != tabID else {
      recorder.record(.info("native_tab_selection_already_current"))
      return nil
    }

    return ActionRequest(
      id: "workspace_tab.select",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
  }

  func dispatchSelectionIfNeeded(
    for window: NSWindow,
    currentSelectedTabID: WorkspaceTabID?,
    dispatch: (ActionRequest) -> ActionDispatchResult
  ) -> ActionDispatchResult? {
    guard
      let request = selectionRequest(
        for: window,
        currentSelectedTabID: currentSelectedTabID
      )
    else {
      return nil
    }

    let result = dispatch(request)
    recorder.record(.info("native_tab_selection_dispatched"))
    return result
  }

  func syncTitles(
    from model: WorkspaceTabStripModel,
    windowAppearanceController: WindowAppearanceController
  ) {
    for tab in model.tabs {
      guard let window = window(for: tab.id) else { continue }
      window.title = tab.title
      windowAppearanceController.apply(to: window)
    }
  }

  private static func shouldSyncNativeSelection(after actionID: ActionID) -> Bool {
    switch actionID {
    case "workspace_tab.select",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.first",
      "workspace_tab.last":
      true
    default:
      false
    }
  }

  private func installSelectionObservers(for window: NSWindow, windowID: ObjectIdentifier) {
    guard selectionObserversByWindow[windowID] == nil else { return }

    let selectionObservers = [
      NSWindow.didBecomeMainNotification,
      NSWindow.didBecomeKeyNotification,
    ].map { notification in
      NotificationCenter.default.addObserver(
        forName: notification,
        object: window,
        queue: .main
      ) { [weak self, weak window] _ in
        MainActor.assumeIsolated { [weak self, weak window] in
          guard let self, let window else { return }
          self.onWindowSelectionObserved?(window)
        }
      }
    }

    let closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { [weak self, weak window] _ in
      MainActor.assumeIsolated { [weak self, weak window] in
        guard let self, let window else { return }
        self.unregister(window)
      }
    }

    selectionObserversByWindow[windowID] = selectionObservers + [closeObserver]
  }

  private func removeSelectionObservers(for windowID: ObjectIdentifier) {
    guard let observers = selectionObserversByWindow.removeValue(forKey: windowID) else {
      return
    }

    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
  }
}
