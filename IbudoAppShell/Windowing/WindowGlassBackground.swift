import AppKit
import SwiftUI

@MainActor
enum WindowGlassEffectConfiguration {
  static var tintColor: NSColor {
    IbudoTheme.nsBackground.withAlphaComponent(IbudoTheme.backgroundOpacity)
  }

  static func apply(to glassEffectView: NSGlassEffectView) {
    apply(to: glassEffectView, tintColor: tintColor)
  }

  static func apply(to glassEffectView: NSGlassEffectView, tintColor: NSColor) {
    glassEffectView.style = .regular
    glassEffectView.tintColor = tintColor
    glassEffectView.cornerRadius = 0
  }
}

@MainActor
final class WindowGlassBackgroundRootView: NSView {
  let glassEffectView = NSGlassEffectView()
  private var glassTopConstraint: NSLayoutConstraint?

  var glassTopOffset: CGFloat {
    glassTopConstraint?.constant ?? 0
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    configureGlassEffectView()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateTitlebarInset()
  }

  override func layout() {
    super.layout()
    updateTitlebarInset()
  }

  func updateTheme() {
    layer?.backgroundColor = NSColor.clear.cgColor
    WindowGlassEffectConfiguration.apply(to: glassEffectView)
    updateTitlebarInset()
  }

  func updateTitlebarInset(from themeFrame: NSView?) {
    glassTopConstraint?.constant = -(themeFrame?.safeAreaInsets.top ?? 0)
  }

  private func configureGlassEffectView() {
    wantsLayer = true

    glassEffectView.translatesAutoresizingMaskIntoConstraints = false
    updateTheme()

    addSubview(glassEffectView)
    let topConstraint = glassEffectView.topAnchor.constraint(equalTo: topAnchor)
    glassTopConstraint = topConstraint
    NSLayoutConstraint.activate([
      topConstraint,
      glassEffectView.leadingAnchor.constraint(equalTo: leadingAnchor),
      glassEffectView.trailingAnchor.constraint(equalTo: trailingAnchor),
      glassEffectView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  private func updateTitlebarInset() {
    updateTitlebarInset(from: window?.contentView?.superview)
  }
}

struct WindowGlassBackground: NSViewRepresentable {
  func makeNSView(context: Context) -> WindowGlassBackgroundRootView {
    WindowGlassBackgroundRootView()
  }

  func updateNSView(_ nsView: WindowGlassBackgroundRootView, context: Context) {
    nsView.updateTheme()
  }
}
