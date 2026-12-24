@preconcurrency import AppKit
import IbudoCommands
import SwiftUI

struct WindowAccessor: NSViewRepresentable {
  let onAttach: ((NSWindow) -> Void)?
  let onResolve: (NSWindow) -> Void

  init(
    onAttach: ((NSWindow) -> Void)? = nil,
    onResolve: @escaping (NSWindow) -> Void
  ) {
    self.onAttach = onAttach
    self.onResolve = onResolve
  }

  func makeNSView(context: Context) -> WindowResolvingView {
    let view = WindowResolvingView(frame: .zero)
    view.onAttach = onAttach
    view.onResolve = onResolve
    return view
  }

  func updateNSView(_ nsView: WindowResolvingView, context: Context) {
    nsView.onAttach = onAttach
    nsView.onResolve = onResolve
    nsView.resolveWindow()
  }
}

final class WindowResolvingView: NSView {
  var onAttach: ((NSWindow) -> Void)?
  var onResolve: ((NSWindow) -> Void)?
  private var attachedWindowIdentifier: ObjectIdentifier?
  private var pendingWindowIdentifier: ObjectIdentifier?
  private var resolvedWindowIdentifier: ObjectIdentifier?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attachWindowIfNeeded()
    resolveWindow()
  }

  private func attachWindowIfNeeded() {
    guard let window else {
      attachedWindowIdentifier = nil
      return
    }
    let windowIdentifier = ObjectIdentifier(window)
    guard attachedWindowIdentifier != windowIdentifier else { return }
    attachedWindowIdentifier = windowIdentifier
    onAttach?(window)
  }

  func resolveWindow() {
    guard let window else {
      attachedWindowIdentifier = nil
      pendingWindowIdentifier = nil
      resolvedWindowIdentifier = nil
      return
    }
    attachWindowIfNeeded()
    let windowIdentifier = ObjectIdentifier(window)
    guard resolvedWindowIdentifier != windowIdentifier else { return }
    guard pendingWindowIdentifier != windowIdentifier else { return }
    pendingWindowIdentifier = windowIdentifier
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self else { return }
      self.pendingWindowIdentifier = nil
      guard let window, self.window === window else { return }
      self.resolvedWindowIdentifier = windowIdentifier
      self.onResolve?(window)
    }
  }
}

struct FocusPresentationSyncView: NSViewRepresentable {
  let window: NSWindow?
  let actionContext: () -> ActionContextSnapshot
  let focusTransitionCoordinator: FocusTransitionCoordinator?

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSView {
    NSView(frame: .zero)
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    context.coordinator.update(
      window: window,
      actionContext: actionContext,
      focusTransitionCoordinator: focusTransitionCoordinator
    )
  }

  @MainActor
  final class Coordinator {
    private weak var window: NSWindow?
    private var windowIdentifier: ObjectIdentifier?
    private var actionContext: () -> ActionContextSnapshot = { ActionContextSnapshot() }
    private weak var focusTransitionCoordinator: FocusTransitionCoordinator?
    nonisolated(unsafe) private var eventMonitor: Any?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    deinit {
      let eventMonitor = eventMonitor
      let observers = observers
      Task { @MainActor in
        if let eventMonitor {
          NSEvent.removeMonitor(eventMonitor)
        }
        observers.forEach(NotificationCenter.default.removeObserver)
      }
    }

    func update(
      window: NSWindow?,
      actionContext: @escaping () -> ActionContextSnapshot,
      focusTransitionCoordinator: FocusTransitionCoordinator?
    ) {
      self.actionContext = actionContext
      self.focusTransitionCoordinator = focusTransitionCoordinator
      let nextIdentifier = window.map(ObjectIdentifier.init)
      guard nextIdentifier != windowIdentifier else {
        syncSoon()
        return
      }
      clearObservers()
      self.window = window
      windowIdentifier = nextIdentifier
      guard let window else { return }
      installObservers(for: window)
      syncSoon()
    }

    private func installObservers(for window: NSWindow) {
      eventMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
      ) { [weak self, weak window] event in
        guard let self, let window else { return event }
        guard event.window === window else { return event }
        Task { @MainActor in
          self.syncSoon()
        }
        return event
      }

      let names: [NSNotification.Name] = [
        NSWindow.didBecomeKeyNotification,
        NSWindow.didResignKeyNotification,
      ]
      observers = names.map { name in
        NotificationCenter.default.addObserver(
          forName: name,
          object: window,
          queue: .main
        ) { [weak self] _ in
          Task { @MainActor in
            self?.syncSoon()
          }
        }
      }
    }

    private func syncSoon() {
      DispatchQueue.main.async { [weak self] in
        self?.sync()
      }
    }

    private func sync() {
      focusTransitionCoordinator?.syncFocusPresentation(
        window: window,
        actionContext: actionContext()
      )
    }

    private func clearObservers() {
      if let eventMonitor {
        NSEvent.removeMonitor(eventMonitor)
      }
      eventMonitor = nil
      observers.forEach(NotificationCenter.default.removeObserver)
      observers.removeAll()
    }
  }
}
