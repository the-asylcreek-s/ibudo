import AppKit
import SwiftUI

@MainActor
enum WindowGlassStyle: Equatable {
  case off
  case regular
  case clear

  var nsGlassStyle: NSGlassEffectView.Style {
    switch self {
    case .off, .regular:
      return .regular
    case .clear:
      return .clear
    }
  }
}

@MainActor
enum WindowGlassEffectConfiguration {
  static var tintColor: NSColor {
    IbudoTheme.nsBackground.withAlphaComponent(IbudoTheme.backgroundOpacity)
  }

  static func apply(to glassEffectView: NSGlassEffectView) {
    apply(to: glassEffectView, tintColor: tintColor, glassStyle: IbudoTheme.backgroundGlass)
  }

  static func apply(
    to glassEffectView: NSGlassEffectView,
    tintColor: NSColor,
    glassStyle: WindowGlassStyle
  ) {
    glassEffectView.isHidden = glassStyle == .off
    glassEffectView.style = glassStyle.nsGlassStyle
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
    NotificationCenter.default.addObserver(
      self, selector: #selector(appearanceDidChange), name: AppAppearanceState.didChange,
      object: nil)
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

  func updateTheme(glassStyle: WindowGlassStyle = IbudoTheme.backgroundGlass) {
    layer?.backgroundColor =
      glassStyle == .off ? IbudoTheme.nsBackgroundSurface.cgColor : NSColor.clear.cgColor
    WindowGlassEffectConfiguration.apply(
      to: glassEffectView,
      tintColor: WindowGlassEffectConfiguration.tintColor,
      glassStyle: glassStyle
    )
    updateTitlebarInset()
  }

  @objc private func appearanceDidChange() {
    updateTheme()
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

/// The background of a pane in its own window, the same as a pane's in the main window.
struct PaneWindowBackground: View {
  var body: some View {
    WindowGlassBackground()
      .overlay { PaneRegionFills() }
  }
}

/// What the main window has between its glass and a pane. Without these the same opacity looks
/// greyer than the theme.
struct PaneRegionFills: View {
  var body: some View {
    AppChromeStyle.regionSunkenFill
      .overlay(AppChromeStyle.regionSunkenFill)
  }
}
