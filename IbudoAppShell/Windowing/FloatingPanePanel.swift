import AppKit
import IbudoCore
import Observation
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
    // Otherwise a click where nothing is drawn reaches the main window.
    ignoresMouseEvents = false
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
    let cards = window.childWindows ?? []
    window.addChildWindow(self, ordered: .above)
    // What the window says about its server stays in front, as it does when it comes up later.
    for card in cards {
      window.removeChildWindow(card)
      window.addChildWindow(card, ordered: .above)
    }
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
    FloatingPaneHole.shared.frame = nil
    parent?.removeChildWindow(self)
    orderOut(nil)
    contentView = nil
  }
}

/// `appearance.floating_pane_blur` and `appearance.floating_pane_shadow`.
@MainActor
@Observable
public final class FloatingPanePreference {
  public static let shared = FloatingPanePreference()
  public private(set) var blur = 0.5
  public private(set) var shadow = 1.0

  private init() {}

  public func apply(blur: Double, shadow: Double) {
    self.blur = blur
    self.shadow = shadow
  }
}

/// Where the main window leaves out its content, so that the floating pane has the same background as
/// a pane in the window.
@MainActor
@Observable
final class FloatingPaneHole {
  static let shared = FloatingPaneHole()
  /// From the window's top left.
  var frame: CGRect?

  private init() {}
}

struct FloatingPaneHoleModifier: ViewModifier {
  @State private var origin = CGPoint.zero

  func body(content: Content) -> some View {
    let hole = FloatingPaneHole.shared.frame
    content
      .onGeometryChange(for: CGPoint.self) {
        $0.frame(in: .global).origin
      } action: {
        origin = $0
      }
      .blur(radius: hole == nil ? 0 : 16 * FloatingPanePreference.shared.blur)
      .clipShape(
        Hole(frame: hole?.offsetBy(dx: -origin.x, dy: -origin.y)), style: FillStyle(eoFill: true))
  }

  private struct Hole: Shape {
    let frame: CGRect?

    func path(in rect: CGRect) -> Path {
      // Content can reach out under the title bar.
      var path = Path(rect.insetBy(dx: -200, dy: -200))
      if let frame {
        path.addPath(
          RoundedRectangle(cornerRadius: FloatingPaneCard.cornerRadius).path(in: frame))
      }
      return path
    }
  }
}

/// The dim around the card. A click on it does nothing, except where the main window's title bar
/// and window buttons are under it.
private final class FloatingPaneBackdrop: NSView {
  private let dim = CAShapeLayer()
  private let lift = CALayer()
  private let liftMask = CAShapeLayer()
  private var card: NSView?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    dim.fillColor = NSColor.black.withAlphaComponent(0.3).cgColor
    dim.fillRule = .evenOdd
    layer?.addSublayer(dim)
    lift.shadowRadius = 36
    lift.shadowOffset = CGSize(width: 0, height: -6)
    liftMask.fillRule = .evenOdd
    lift.mask = liftMask
    layer?.addSublayer(lift)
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

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let main = window?.parent
    let titlebar = main.map { $0.frame.height - $0.contentLayoutRect.maxY } ?? 0
    let size = NSSize(
      width: bounds.width * 0.9, height: min(bounds.height * 0.9, bounds.height - 2 * titlebar))
    let frame = backingAlignedRect(
      NSRect(
        x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
        width: size.width, height: size.height),
      options: .alignAllEdgesNearest)
    card?.frame = frame
    if main != nil {
      FloatingPaneHole.shared.frame = CGRect(
        x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }
    // The main window's corners, and nothing under the card.
    let path = CGMutablePath()
    path.addRoundedRect(in: bounds, cornerWidth: 16, cornerHeight: 16)
    let cardPath = CGPath(
      roundedRect: frame, cornerWidth: FloatingPaneCard.cornerRadius,
      cornerHeight: FloatingPaneCard.cornerRadius, transform: nil)
    path.addPath(cardPath)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dim.path = path
    lift.frame = bounds
    lift.shadowPath = cardPath
    // The same shadow looks much heavier on a light window.
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    lift.shadowOpacity = Float(FloatingPanePreference.shared.shadow * (isDark ? 1 : 0.4))
    liftMask.path = path
    CATransaction.commit()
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
