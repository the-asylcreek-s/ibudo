import AppKit
import IbudoCore
import SwiftUI

/// A window with one terminal pane of its own.
public protocol PaneWindow: NSPanel {
  /// Types a key into the pane, for a keybinding that sends another key.
  var sendKey: (InputKeyStroke) -> Void { get }
  var holdsSSH: Bool { get }
}

/// A popup window. It takes the keyboard without bringing the app forward and is never the main
/// window. Minimised, it is a second one of these, a row that never takes the keyboard.
public final class PanePopupPanel: NSPanel, PaneWindow {
  public var sendKey: (InputKeyStroke) -> Void = { _ in }
  public var holdsSSH = false
  public var becameKey: () -> Void = {}
  private let isRow: Bool

  public init(contentRect: NSRect, isRow: Bool = false) {
    self.isRow = isRow
    super.init(
      contentRect: contentRect,
      // Clicks do not reach a title bar's area in a window that cannot take the keyboard.
      styleMask: isRow
        ? [.borderless, .nonactivatingPanel]
        : [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
      backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    if isRow {
      hasShadow = true
    } else {
      contentMinSize = NSSize(width: 190, height: 100)
      titleVisibility = .hidden
      titlebarAppearsTransparent = true
      for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        standardWindowButton(button)?.isHidden = true
      }
    }
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    hidesOnDeactivate = false
    canHide = false
    isReleasedWhenClosed = false
  }

  public var visibleScreenFrame: NSRect { (screen ?? NSScreen.main)?.visibleFrame ?? frame }

  /// The window keeps the size the user gave it. A hosting view that is itself the content view
  /// resizes the window to an animated change of its content, whatever its sizing options.
  public func setContent<Content: View>(_ content: NSHostingView<Content>) {
    let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
    content.sizingOptions = []
    content.frame = container.bounds
    content.autoresizingMask = [.width, .height]
    container.addSubview(content)
    contentView = container
    content.layoutSubtreeIfNeeded()
  }

  public override func becomeKey() {
    super.becomeKey()
    becameKey()
  }

  public override var canBecomeKey: Bool { !isRow }
  public override var canBecomeMain: Bool { false }

  // Tiling window managers such as AeroSpace leave a window of no standard kind alone.
  public override func accessibilitySubrole() -> NSAccessibility.Subrole? { .unknown }
}

extension NSApplication {
  /// The key window unless that is a popup, which sheets and dialogs never belong to.
  public var keyWindowExceptPopup: NSWindow? {
    keyWindow is PanePopupPanel ? nil : keyWindow
  }
}
