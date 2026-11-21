import AppKit
import SwiftUI

/// Marks the palette's own surface. The palette is modal: a click anywhere else in its window,
/// including AppKit chrome the SwiftUI backdrop does not cover, dismisses it instead of reaching the app.
struct CommandPaletteSurface: NSViewRepresentable {
  func makeNSView(context: Context) -> CommandPaletteSurfaceView { CommandPaletteSurfaceView() }
  func updateNSView(_ view: CommandPaletteSurfaceView, context: Context) {}
}

final class CommandPaletteSurfaceView: NSView {
  fileprivate static let surfaces = NSHashTable<CommandPaletteSurfaceView>.weakObjects()

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { Self.surfaces.add(self) }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension CommandPaletteController {
  /// An outside click peels the nested action list first, then closes the palette.
  public func dismissFromOutsideClick() {
    if isActionListOpen {
      dismissActionListFromOverlay()
    } else {
      close()
    }
  }
}

@MainActor
enum CommandPaletteOutsideInteraction {
  /// Whether a click at `point` (window coordinates) misses every palette surface in `window`.
  static func isOutside(_ point: NSPoint, in window: NSWindow) -> Bool {
    !CommandPaletteSurfaceView.surfaces.allObjects.contains { surface in
      surface.window === window && !surface.isHiddenOrHasHiddenAncestor
        && surface.convert(surface.bounds, to: nil).contains(point)
    }
  }
}

/// Watches the host window while the palette is open: outside clicks are consumed and dismiss it,
/// and switching to another app closes it.
@MainActor
final class CommandPaletteOutsideInteractionMonitor {
  private var mouseMonitor: Any?
  private var resignObserver: NSObjectProtocol?

  func install(
    window: NSWindow,
    isOpen: @escaping @MainActor () -> Bool,
    dismiss: @escaping @MainActor () -> Void,
    close: @escaping @MainActor () -> Void
  ) {
    remove()
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
      [weak window] event in
      let eventWindow = event.window
      let location = event.locationInWindow
      let consumed = MainActor.assumeIsolated {
        guard let window, eventWindow === window, isOpen(),
          CommandPaletteOutsideInteraction.isOutside(location, in: window)
        else { return false }
        dismiss()
        return true
      }
      return consumed ? nil : event
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated { if isOpen() { close() } }
    }
  }

  func remove() {
    if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    mouseMonitor = nil
    resignObserver = nil
  }
}
