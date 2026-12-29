import AppKit
import IbudoCore
import SwiftUI

/// The floating pane's window: a see-through child of the main window with exactly its frame, which
/// dims it and draws the card in the centre. Being on top with the keyboard, it keeps the mouse,
/// drags and keys away from what is behind.
public final class FloatingPanePanel: NSPanel, PaneWindow {
  public var sendKey: (InputKeyStroke) -> Void = { _ in }
  public var holdsSSH = false
  /// Closes the floating pane, for the close keybinding pressed in this window.
  public var requestClose: () -> Void = {}
  private var observers: [NSObjectProtocol] = []

  public init() {
    super.init(
      // Miniaturizable only so the menu can still minimise, also with ⌘M.
      contentRect: .zero, styleMask: [.borderless, .miniaturizable], backing: .buffered,
      defer: false)
    contentView = FloatingPaneBackdrop()
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary]
  }

  public override var canBecomeKey: Bool { true }

  // Tiling window managers such as AeroSpace leave a window of no standard kind alone.
  public override func accessibilitySubrole() -> NSAccessibility.Subrole? { .unknown }

  public override func performMiniaturize(_ sender: Any?) {
    parent?.performMiniaturize(sender)
  }

  public func setCard<Card: View>(_ card: Card) {
    (contentView as? FloatingPaneBackdrop)?.setCard(NSHostingView(rootView: card))
  }

  /// Puts this window over `window` and gives it the keyboard.
  public func cover(_ window: NSWindow) {
    setFrame(window.frame, display: false)
    window.addChildWindow(self, ordered: .above)
    let center = NotificationCenter.default
    observers = [
      // A child window follows its parent's moves, but not its size.
      center.addObserver(
        forName: NSWindow.didResizeNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let parent = self.parent else { return }
          self.setFrame(parent.frame, display: true)
        }
      },
      // A notification or a command can make the main window key.
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in
          guard self?.parent != nil else { return }
          self?.makeKey()
        }
      },
    ]
    makeKey()
  }

  public func dismiss() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    parent?.removeChildWindow(self)
    orderOut(nil)
    contentView = nil
  }
}

/// The dim around the card. A click on it does nothing, except where the main window's title bar
/// and window buttons are under it.
private final class FloatingPaneBackdrop: NSView {
  private var card: NSView?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
    // The main window's corners.
    layer?.cornerRadius = 16
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func setCard(_ view: NSHostingView<some View>) {
    card?.removeFromSuperview()
    view.sizingOptions = []
    card = view
    addSubview(view)
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  override func layout() {
    super.layout()
    let size = NSSize(
      width: min(max(bounds.width * 0.82, 480), 1280, bounds.width - 24),
      height: min(max(bounds.height * 0.8, 320), 900, bounds.height - 24))
    card?.frame = backingAlignedRect(
      NSRect(
        x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
        width: size.width, height: size.height),
      options: .alignAllEdgesNearest)
  }

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    guard let window, let main = window.parent else { return }
    let point = main.convertPoint(fromScreen: window.convertPoint(toScreen: event.locationInWindow))
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      if let button = main.standardWindowButton(type), !button.isHidden,
        button.bounds.contains(button.convert(point, from: nil))
      {
        return button.performClick(nil)
      }
    }
    if point.y >= main.contentLayoutRect.maxY {
      main.performDrag(with: event)
    }
  }
}
