import AppKit

/// The popup window. It takes the keyboard without bringing the app forward and is never the main
/// window.
public final class PanePopupPanel: NSPanel {
  public init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
      backing: .buffered, defer: false)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      standardWindowButton(button)?.isHidden = true
    }
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    hidesOnDeactivate = false
    canHide = false
    isReleasedWhenClosed = false
    contentMinSize = NSSize(width: 190, height: 100)
  }

  public override var canBecomeKey: Bool { true }
  public override var canBecomeMain: Bool { false }

  // Tiling window managers such as AeroSpace leave a window of no standard kind alone.
  public override func accessibilitySubrole() -> NSAccessibility.Subrole? { .unknown }
}

extension NSApplication {
  /// The key window unless that is the popup, which sheets and dialogs never belong to.
  public var keyWindowExceptPopup: NSWindow? {
    keyWindow is PanePopupPanel ? nil : keyWindow
  }
}
