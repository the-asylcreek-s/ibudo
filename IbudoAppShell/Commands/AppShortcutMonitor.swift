import AppKit
import IbudoCommands

@MainActor
public final class AppShortcutMonitor {
  private let route: (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision
  private let eventFilter: (NSEvent) -> Bool
  private let handleUnadapted: @MainActor (NSEvent) -> Bool
  private var keyMonitor: LocalEventMonitor?

  public var isInstalled: Bool {
    keyMonitor != nil
  }

  public init(
    route: @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision,
    eventFilter: @escaping (NSEvent) -> Bool = { _ in true },
    handleUnadapted: @escaping @MainActor (NSEvent) -> Bool = CommandPaletteKeyboardInput.handleUnadapted
  ) {
    self.route = route
    self.eventFilter = eventFilter
    self.handleUnadapted = handleUnadapted
  }

  public func install() {
    guard keyMonitor == nil else {
      return
    }

    keyMonitor = LocalEventMonitor(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.handle(event)
    }
  }

  func handle(_ event: NSEvent) -> NSEvent? {
    guard eventFilter(event) || CommandPaletteKeyboardInput.owns(event.window) else {
      return event
    }
    // This monitor consumes palette keys, so it hides the ⌘N hints rather than a later monitor.
    if CommandPaletteKeyboardInput.owns(event.window) { CommandPaletteNumberHints.shared.keyDown() }

    guard let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
      return handleUnadapted(event) ? nil : event
    }

    switch route(event, keyEvent) {
    case .handled, .dispatch:
      return nil
    case .terminalPassthrough, .nativeInputPassthrough, .appKitPassthrough:
      return event
    }
  }

  public func uninstall() {
    guard let keyMonitor else {
      return
    }

    keyMonitor.invalidate()
    self.keyMonitor = nil
  }
}

public final class LocalEventMonitor {
  private var token: Any?

  public init(
    matching mask: NSEvent.EventTypeMask,
    handler: @escaping (NSEvent) -> NSEvent?
  ) {
    token = NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
  }

  deinit {
    invalidate()
  }

  public func invalidate() {
    guard let token else {
      return
    }

    NSEvent.removeMonitor(token)
    self.token = nil
  }
}
