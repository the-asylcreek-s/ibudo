import AppKit
import SwiftUI

struct WindowAccessor: NSViewRepresentable {
  let onResolve: (NSWindow) -> Void

  func makeNSView(context: Context) -> WindowResolvingView {
    let view = WindowResolvingView(frame: .zero)
    view.onResolve = onResolve
    return view
  }

  func updateNSView(_ nsView: WindowResolvingView, context: Context) {
    nsView.onResolve = onResolve
    nsView.resolveWindow()
  }
}

final class WindowResolvingView: NSView {
  var onResolve: ((NSWindow) -> Void)?
  private var pendingWindowIdentifier: ObjectIdentifier?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    resolveWindow()
  }

  func resolveWindow() {
    guard let window else { return }
    let windowIdentifier = ObjectIdentifier(window)
    guard pendingWindowIdentifier != windowIdentifier else { return }
    pendingWindowIdentifier = windowIdentifier
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self else { return }
      self.pendingWindowIdentifier = nil
      guard let window, self.window === window else { return }
      self.onResolve?(window)
    }
  }
}
