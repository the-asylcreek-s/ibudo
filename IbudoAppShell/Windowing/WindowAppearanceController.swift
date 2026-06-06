import AppKit

@MainActor
public struct WindowAppearancePlan: Equatable {
  public let title: String
  public let isOpaque: Bool
  public let backgroundColor: NSColor
  public let prefersLiquidGlass: Bool
  public let usesPrivateCompositorBlur: Bool

  public static let `default` = WindowAppearancePlan(
    title: "Ibudo",
    isOpaque: false,
    backgroundColor: .clear,
    prefersLiquidGlass: true,
    usesPrivateCompositorBlur: false
  )

  public init(
    title: String,
    isOpaque: Bool,
    backgroundColor: NSColor,
    prefersLiquidGlass: Bool,
    usesPrivateCompositorBlur: Bool
  ) {
    self.title = title
    self.isOpaque = isOpaque
    self.backgroundColor = backgroundColor
    self.prefersLiquidGlass = prefersLiquidGlass
    self.usesPrivateCompositorBlur = usesPrivateCompositorBlur
  }
}

public final class WindowAppearanceController {
  private let recorder: AppLifecycleRecording

  public convenience init() {
    self.init(recorder: AppLifecycleLogger.shared)
  }

  init(recorder: AppLifecycleRecording) {
    self.recorder = recorder
  }

  @MainActor
  public func apply(_ plan: WindowAppearancePlan = .default, to window: NSWindow?) {
    guard let window else {
      recorder.record(.warning("window_appearance_missing_window"))
      return
    }

    window.title = plan.title
    window.isOpaque = plan.isOpaque
    window.backgroundColor = plan.backgroundColor
    window.contentView?.wantsLayer = true
    window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor

    if plan.prefersLiquidGlass {
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.styleMask.insert(.fullSizeContentView)
      Self.hideTitlebarDecoration(in: window)
      Self.neutralizeTitlebarSafeArea(in: window)
    }
  }

  @MainActor
  private static func hideTitlebarDecoration(in window: NSWindow) {
    guard let themeFrame = window.contentView?.superview else { return }

    for view in themeFrame.subviews {
      let name = NSStringFromClass(type(of: view))
      guard name.contains("NSTitlebarContainerView") else { continue }

      view.wantsLayer = true
      view.layer?.backgroundColor = NSColor.clear.cgColor
      view.layer?.isOpaque = false

      for child in view.subviews {
        let childName = NSStringFromClass(type(of: child))
        if childName.contains("NSTitlebarDecorationView")
          || childName.contains("NSTitlebarBackgroundView")
        {
          child.isHidden = true
        }
        if childName.contains("NSTitlebarView") {
          child.wantsLayer = true
          child.layer?.backgroundColor = NSColor.clear.cgColor
          child.layer?.isOpaque = false
        }
      }
    }
  }

  @MainActor
  private static func neutralizeTitlebarSafeArea(in window: NSWindow) {
    if #available(macOS 26.0, *) {
      guard let contentView = window.contentView else { return }
      contentView.additionalSafeAreaInsets.top = 0
      contentView.additionalSafeAreaInsets.top = -contentView.safeAreaInsets.top
    }
  }
}
