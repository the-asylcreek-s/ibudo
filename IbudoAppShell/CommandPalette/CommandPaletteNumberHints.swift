import AppKit
import Observation

/// Whether the ⌘N row-number badges are showing: ⌘ held alone for the delay, hidden by anything else.
@MainActor
@Observable
public final class CommandPaletteNumberHints {
  /// The palette is a single window-level surface, so one instance serves it; the bootstrap sets the delay.
  public static let defaultDelayMilliseconds = 200
  public static let shared = CommandPaletteNumberHints(delayMilliseconds: defaultDelayMilliseconds)

  /// Updates the delay in place, so views and monitors already holding `shared` keep working.
  public static func configureShared(delayMilliseconds: Int) {
    shared.delay = .milliseconds(delayMilliseconds)
  }

  private(set) var isVisible = false

  @ObservationIgnored private var delay: Duration
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private var timer: Task<Void, Never>?

  init(
    delayMilliseconds: Int,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    delay = .milliseconds(delayMilliseconds)
    self.sleep = sleep
  }

  func modifiersChanged(commandOnly: Bool) {
    guard commandOnly else { return reset() }
    // A live (not cancelled) timer means the delay is already running.
    guard !isVisible, timer?.isCancelled ?? true else { return }
    guard delay > .zero else {
      isVisible = true
      return
    }
    timer = Task { [weak self, delay, sleep] in
      try? await sleep(delay)
      guard !Task.isCancelled else { return }
      self?.isVisible = true
    }
  }

  func keyDown() { reset() }

  func reset() {
    timer?.cancel()
    isVisible = false
  }

  func waitForTimerForTesting() async { await timer?.value }
}

/// Feeds ⌘ holds into the hints state while the palette is open; key presses arrive via `AppShortcutMonitor`.
@MainActor
final class CommandPaletteModifierMonitor {
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  func install(
    window: NSWindow, hints: CommandPaletteNumberHints, isOpen: @escaping @MainActor () -> Bool
  ) {
    remove()
    // Key presses hide the hints from `AppShortcutMonitor`, which consumes palette keys first.
    monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak window] event in
      let flags = event.modifierFlags
      guard let window, event.window === window else { return event }
      MainActor.assumeIsolated {
        guard isOpen() else { return hints.reset() }
        hints.modifiersChanged(commandOnly: Self.isCommandOnly(flags))
      }
      return event
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: .main
    ) { _ in
      MainActor.assumeIsolated { hints.reset() }
    }
  }

  func remove() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    monitor = nil
    resignObserver = nil
  }

  static func isCommandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
    flags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .function, .numericPad]) == [.command]
  }
}
