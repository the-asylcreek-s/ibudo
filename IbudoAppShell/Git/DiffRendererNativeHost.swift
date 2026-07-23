import AppKit
import SwiftUI

@MainActor
public struct DiffRendererNativeHost: NSViewRepresentable {
  public let runtimeView: NSView?
  public let isVisible: Bool
  public let isKeyboardFocused: Bool
  public let keyboardFocusRevision: UInt64
  public let claimPaneFocus: @MainActor () -> Bool
  public let setRuntimeVisible: @MainActor (Bool) -> Void
  public let focusRuntime: @MainActor () -> Void
  public let attachmentDidChange: @MainActor () -> Void

  public init(
    runtimeView: NSView?,
    isVisible: Bool,
    isKeyboardFocused: Bool,
    keyboardFocusRevision: UInt64 = 0,
    claimPaneFocus: @escaping @MainActor () -> Bool,
    setRuntimeVisible: @escaping @MainActor (Bool) -> Void,
    focusRuntime: @escaping @MainActor () -> Void,
    attachmentDidChange: @escaping @MainActor () -> Void
  ) {
    self.runtimeView = runtimeView
    self.isVisible = isVisible
    self.isKeyboardFocused = isKeyboardFocused
    self.keyboardFocusRevision = keyboardFocusRevision
    self.claimPaneFocus = claimPaneFocus
    self.setRuntimeVisible = setRuntimeVisible
    self.focusRuntime = focusRuntime
    self.attachmentDidChange = attachmentDidChange
  }

  public func makeNSView(context: Context) -> DiffRendererHostContainerView {
    DiffRendererHostContainerView()
  }

  public func updateNSView(_ container: DiffRendererHostContainerView, context: Context) {
    container.claimPaneFocus = claimPaneFocus
    container.isHidden = !isVisible
    container.setAccessibilityHidden(!isVisible)
    setRuntimeVisible(isVisible)
    container.install(runtimeView, attachmentDidChange: attachmentDidChange)
    container.updateFocus(
      isVisible: isVisible,
      isKeyboardFocused: isKeyboardFocused,
      keyboardFocusRevision: keyboardFocusRevision,
      focusRuntime: focusRuntime)
  }
}

@MainActor
public final class DiffRendererHostContainerView: NSView, PaneOwnedTextInputResponder {
  var claimPaneFocus: @MainActor () -> Bool = { false }
  var attachmentDidChange: @MainActor () -> Void = {}
  private var lastMouseDownClaim: (eventNumber: Int, accepted: Bool)?
  private var wasFocusEligible = false
  private var lastKeyboardFocusRevision: UInt64?
  private var pendingFocusRuntime: (@MainActor () -> Void)?

  public override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden else { return nil }
    let hitView = super.hitTest(point)
    if hitView != nil {
      guard claimPaneFocusForCurrentMouseDown() else { return nil }
    }
    return hitView
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attachmentDidChange()
  }

  func install(
    _ runtimeView: NSView?,
    attachmentDidChange: @escaping @MainActor () -> Void
  ) {
    self.attachmentDidChange = attachmentDidChange
    guard let runtimeView else {
      subviews.forEach { $0.removeFromSuperview() }
      return
    }
    guard runtimeView.superview !== self else { return }
    subviews.forEach { $0.removeFromSuperview() }
    runtimeView.removeFromSuperview()
    runtimeView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(runtimeView)
    NSLayoutConstraint.activate([
      runtimeView.leadingAnchor.constraint(equalTo: leadingAnchor),
      runtimeView.trailingAnchor.constraint(equalTo: trailingAnchor),
      runtimeView.topAnchor.constraint(equalTo: topAnchor),
      runtimeView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    attachmentDidChange()
  }

  func updateFocus(
    isVisible: Bool,
    isKeyboardFocused: Bool,
    keyboardFocusRevision: UInt64 = 0,
    focusRuntime: @escaping @MainActor () -> Void
  ) {
    let isFocusEligible = isVisible && isKeyboardFocused
    if isFocusEligible,
      !wasFocusEligible || lastKeyboardFocusRevision != keyboardFocusRevision
    {
      pendingFocusRuntime = focusRuntime
      needsLayout = true
    } else if !isFocusEligible {
      pendingFocusRuntime = nil
    }
    wasFocusEligible = isFocusEligible
    lastKeyboardFocusRevision = keyboardFocusRevision
  }

  public override func layout() {
    super.layout()
    let focusRuntime = pendingFocusRuntime
    pendingFocusRuntime = nil
    focusRuntime?()
  }

  private func claimPaneFocusForCurrentMouseDown() -> Bool {
    guard let event = NSApp.currentEvent, event.window === window else { return true }
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      return acceptMouseDown(eventNumber: event.eventNumber)
    default:
      return true
    }
  }

  func acceptMouseDown(eventNumber: Int) -> Bool {
    guard !isHidden else { return false }
    if let lastMouseDownClaim, lastMouseDownClaim.eventNumber == eventNumber {
      return lastMouseDownClaim.accepted
    }
    let accepted = claimPaneFocus()
    lastMouseDownClaim = (eventNumber, accepted)
    return accepted
  }
}
