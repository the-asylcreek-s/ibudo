import AppKit
import IbudoCommands
import IbudoCore

public enum WindowTitlebarTabChrome: Equatable, Sendable {
  case appManagedTabs
  case native
  case current
}

@MainActor
public struct WindowAppearancePlan: Equatable {
  public let title: String
  public let isOpaque: Bool
  public let backgroundColor: NSColor
  public let prefersLiquidGlass: Bool
  public let titlebarTabChrome: WindowTitlebarTabChrome

  public static let `default` = WindowAppearancePlan(
    title: "Ibudo",
    isOpaque: false,
    backgroundColor: .clear,
    prefersLiquidGlass: true,
    titlebarTabChrome: .appManagedTabs
  )

  public init(
    title: String,
    isOpaque: Bool,
    backgroundColor: NSColor,
    prefersLiquidGlass: Bool,
    titlebarTabChrome: WindowTitlebarTabChrome = .appManagedTabs
  ) {
    self.title = title
    self.isOpaque = isOpaque
    self.backgroundColor = backgroundColor
    self.prefersLiquidGlass = prefersLiquidGlass
    self.titlebarTabChrome = titlebarTabChrome
  }
}

@MainActor
public final class WindowAppearanceController {
  private let recorder: AppLifecycleRecording
  private let onNativeTabCreateRequested: (@MainActor () -> Void)?
  private static var appManagedTitlebarAccessoryCoordinators:
    [ObjectIdentifier: AppManagedTitlebarAccessoryTabChromeCoordinator] = [:]
  private static var nativeTitlebarCoordinators:
    [ObjectIdentifier: NativeTitlebarTabChromeCoordinator] = [:]
  private static var nativeTabCreateResponders: [ObjectIdentifier: NativeTabCreateResponder] = [:]
  static let nativeTabBarResyncDelays: [DispatchTimeInterval] = [
    .milliseconds(0),
    .milliseconds(16),
    .milliseconds(64),
    .milliseconds(150),
  ]

  public convenience init() {
    self.init(recorder: AppLifecycleLogger.shared)
  }

  public init(
    recorder: AppLifecycleRecording,
    onNativeTabCreateRequested: (@MainActor () -> Void)? = nil
  ) {
    self.recorder = recorder
    self.onNativeTabCreateRequested = onNativeTabCreateRequested
  }

  @MainActor
  public func apply(
    _ plan: WindowAppearancePlan = .default,
    to window: NSWindow?,
    workspaceSwitcherModel: @escaping @MainActor () -> WorkspaceSwitcherModel = { .placeholder },
    workspaceTabStripModel: @escaping @MainActor () -> WorkspaceTabStripModel = { .placeholder },
    workspaceGraphID: @escaping @MainActor () -> UUID? = { nil },
    dispatchRemoteWorkspaceAction: (
      @MainActor (
        WorkspaceSwitcherAction, ActionDispatchConfirmation
      ) -> ActionDispatchResult
    )? = nil,
    onWorkspaceTabDragCancelled:
      @escaping @MainActor (WorkspaceID, WorkspaceTabDragCancellation) -> Void = { _, _ in },
    dispatchWorkspaceAction:
      @escaping @MainActor (
        ActionRequest,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Workspace dispatch unavailable",
            diagnosticCode: "workspace_dispatch_unavailable"
          )
        )
      },
    dispatchWorkspaceTabAction: @escaping @MainActor (ActionRequest) -> ActionDispatchResult = {
      _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab dispatch unavailable",
          diagnosticCode: "workspace_tab_dispatch_unavailable"
        )
      )
    }
  ) {
    guard let window else {
      recorder.record(.warning("window_appearance_missing_window"))
      return
    }
    let title = Self.resolvedWindowTitle(for: plan, in: window)

    window.title = title
    window.isOpaque = plan.isOpaque
    window.backgroundColor = plan.backgroundColor
    window.contentView?.wantsLayer = true
    window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor

    switch plan.titlebarTabChrome {
    case .appManagedTabs:
      guard window.styleMask.contains(.titled) else {
        recorder.record(.warning("window_appearance_tab_chrome_unavailable"))
        recorder.record(.warning("window_appearance_tab_chrome_fallback"))
        Self.applyCurrentChrome(plan, to: window)
        return
      }

      Self.removeNativeTitlebarCoordinator(for: window)
      Self.removeNativeTabCreateResponder(for: window)
      let coordinator = Self.appManagedCoordinator(for: window, recorder: recorder)
      coordinator.apply(
        title: title,
        backgroundColor: Self.resolvedTitlebarBackground(for: plan.backgroundColor),
        workspaceSwitcherModel: workspaceSwitcherModel,
        workspaceTabStripModel: workspaceTabStripModel,
        workspaceGraphID: workspaceGraphID,
        dispatchRemoteWorkspaceAction: dispatchRemoteWorkspaceAction,
        dispatchWorkspaceAction: dispatchWorkspaceAction,
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        onDragCancelled: onWorkspaceTabDragCancelled
      )
    case .native:
      guard window.styleMask.contains(.titled) else {
        recorder.record(.warning("window_appearance_tab_chrome_unavailable"))
        recorder.record(.warning("window_appearance_tab_chrome_fallback"))
        Self.applyCurrentChrome(plan, to: window)
        return
      }

      Self.removeAppManagedTitlebarAccessoryCoordinator(for: window)
      let coordinator = Self.coordinator(
        for: window,
        recorder: recorder,
        onNativeTabCreateRequested: onNativeTabCreateRequested
      )
      Self.installNativeTabCreateResponder(
        for: window,
        onNativeTabCreateRequested: onNativeTabCreateRequested
      )
      coordinator.apply(
        title: title,
        backgroundColor: Self.resolvedTitlebarBackground(for: plan.backgroundColor)
      )
    case .current:
      recorder.record(.warning("window_appearance_tab_chrome_fallback"))
      Self.applyCurrentChrome(plan, to: window)
    }
  }

  @MainActor
  public func refreshAppManagedTitlebarAccessory(for window: NSWindow?) {
    guard let window = window?.sheetParent ?? window else { return }
    Self.appManagedTitlebarAccessoryCoordinators[ObjectIdentifier(window)]?.refresh()
  }

  static func refreshEffectiveAppearance() {
    for coordinator in appManagedTitlebarAccessoryCoordinators.values {
      coordinator.refreshAppearance()
    }
    for coordinator in nativeTitlebarCoordinators.values {
      coordinator.refreshAppearance()
    }
  }

  @MainActor
  public func refreshTitlebarTitleVisibility(for window: NSWindow?) {
    guard let window, window.styleMask.contains(.titled) else { return }
    let windowIdentifier = ObjectIdentifier(window)
    guard
      Self.appManagedTitlebarAccessoryCoordinators[windowIdentifier] != nil
        || Self.nativeTitlebarCoordinators[windowIdentifier] != nil
        || window.toolbar?.identifier == nativeTitlebarToolbarIdentifier
    else { return }
    window.titleVisibility = .hidden
  }

  @MainActor
  private static func applyCurrentChrome(_ plan: WindowAppearancePlan, to window: NSWindow) {
    WindowAppearanceController.removeAppManagedTitlebarAccessoryCoordinator(for: window)
    WindowAppearanceController.removeNativeTitlebarCoordinator(for: window)
    WindowAppearanceController.removeNativeTabCreateResponder(for: window)
    if window.toolbar?.identifier == nativeTitlebarToolbarIdentifier {
      window.toolbar = nil
    }
    window.toolbarStyle = .automatic
    if plan.prefersLiquidGlass {
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.styleMask.insert(.fullSizeContentView)
      Self.hideTitlebarDecoration(in: window)
      Self.neutralizeTitlebarSafeArea(in: window)
    }
  }

  @MainActor
  private static func appManagedCoordinator(
    for window: NSWindow,
    recorder: AppLifecycleRecording
  ) -> AppManagedTitlebarAccessoryTabChromeCoordinator {
    let key = ObjectIdentifier(window)

    if let existing = appManagedTitlebarAccessoryCoordinators[key] {
      if !existing.isAttached(to: window) {
        removeAppManagedTitlebarAccessoryCoordinator(forWindowID: key)
        return appManagedCoordinator(for: window, recorder: recorder)
      }
      return existing
    }

    let coordinator = AppManagedTitlebarAccessoryTabChromeCoordinator(
      window: window,
      recorder: recorder
    )
    appManagedTitlebarAccessoryCoordinators[key] = coordinator
    return coordinator
  }

  @MainActor
  private static func coordinator(
    for window: NSWindow,
    recorder: AppLifecycleRecording,
    onNativeTabCreateRequested: (@MainActor () -> Void)?
  ) -> NativeTitlebarTabChromeCoordinator {
    let key = ObjectIdentifier(window)

    if let existing = nativeTitlebarCoordinators[key] {
      if !existing.isAttached(to: window) {
        removeNativeTitlebarCoordinator(forWindowID: key)
        return coordinator(
          for: window,
          recorder: recorder,
          onNativeTabCreateRequested: onNativeTabCreateRequested
        )
      }
      existing.onNativeTabCreateRequested = onNativeTabCreateRequested
      return existing
    }

    let coordinator = NativeTitlebarTabChromeCoordinator(
      window: window,
      recorder: recorder,
      onNativeTabCreateRequested: onNativeTabCreateRequested
    )
    nativeTitlebarCoordinators[key] = coordinator
    return coordinator
  }

  @MainActor
  static func removeAppManagedTitlebarAccessoryCoordinator(for window: NSWindow) {
    removeAppManagedTitlebarAccessoryCoordinator(forWindowID: ObjectIdentifier(window))
  }

  @MainActor
  static func removeAppManagedTitlebarAccessoryCoordinator(
    forWindowID windowIdentifier: ObjectIdentifier
  ) {
    appManagedTitlebarAccessoryCoordinators.removeValue(forKey: windowIdentifier)?.invalidate()
  }

  @MainActor
  private static func installNativeTabCreateResponder(
    for window: NSWindow,
    onNativeTabCreateRequested: (@MainActor () -> Void)?
  ) {
    let key = ObjectIdentifier(window)

    guard let onNativeTabCreateRequested else {
      removeNativeTabCreateResponder(for: window)
      return
    }

    if let existing = nativeTabCreateResponders[key] {
      if !existing.isAttached(to: window) {
        removeNativeTabCreateResponder(forWindowID: key)
        return installNativeTabCreateResponder(
          for: window,
          onNativeTabCreateRequested: onNativeTabCreateRequested
        )
      }
      existing.onCreate = onNativeTabCreateRequested
      return
    }

    nativeTabCreateResponders[key] = NativeTabCreateResponder(
      window: window,
      onCreate: onNativeTabCreateRequested
    )
  }

  @MainActor
  private static func removeNativeTabCreateResponder(for window: NSWindow) {
    removeNativeTabCreateResponder(forWindowID: ObjectIdentifier(window))
  }

  @MainActor
  static func removeNativeTabCreateResponder(forWindowID windowIdentifier: ObjectIdentifier) {
    nativeTabCreateResponders.removeValue(forKey: windowIdentifier)?.invalidate()
  }

  @MainActor
  static func removeNativeTitlebarCoordinator(for window: NSWindow) {
    removeNativeTitlebarCoordinator(
      forWindowID: ObjectIdentifier(window),
      skipCoordinatorInvalidation: false
    )
  }

  @MainActor
  static func removeNativeTitlebarCoordinator(
    forWindowID windowIdentifier: ObjectIdentifier,
    skipCoordinatorInvalidation: Bool = false
  ) {
    guard let coordinator = nativeTitlebarCoordinators.removeValue(forKey: windowIdentifier)
    else { return }
    if !skipCoordinatorInvalidation {
      coordinator.invalidate()
    }
    removeNativeTabCreateResponder(forWindowID: windowIdentifier)
  }

  @MainActor
  static func resolvedTitlebarBackground(for color: NSColor) -> NSColor {
    if color == .clear { return IbudoTheme.nsBackgroundSurface }
    return color
  }

  @MainActor
  static func resolvedWindowTitle(for plan: WindowAppearancePlan, in window: NSWindow) -> String {
    if plan.title == WindowAppearancePlan.default.title,
      !window.title.isEmpty,
      window.title != WindowAppearancePlan.default.title
    {
      return window.title
    }
    return plan.title
  }
}

@MainActor
private final class NativeTabCreateResponder: NSResponder {
  private weak var window: NSWindow?
  var onCreate: (@MainActor () -> Void)?

  init(window: NSWindow, onCreate: @escaping @MainActor () -> Void) {
    self.window = window
    self.onCreate = onCreate
    super.init()
    nextResponder = window.nextResponder
    window.nextResponder = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    nil
  }

  func invalidate() {
    guard let window else { return }
    if window.nextResponder === self {
      window.nextResponder = nextResponder
    }
    nextResponder = nil
  }

  func isAttached(to window: NSWindow) -> Bool {
    self.window === window
  }

  @IBAction override func newWindowForTab(_ sender: Any?) {
    onCreate?()
  }
}

extension WindowAppearanceController {
  private static let titlebarGlassIdentifier = NSUserInterfaceItemIdentifier(
    "com.ibudo.titlebar.glass"
  )

  @MainActor
  static func applyNativeTitlebarDecorations(to window: NSWindow, backgroundColor: NSColor) -> Bool
  {
    guard window.styleMask.contains(.titled) else { return false }
    guard let themeFrame = window.contentView?.superview else { return false }
    var appliedDecorations = false

    for view in themeFrame.subviews {
      let name = NSStringFromClass(type(of: view))
      guard name.contains("NSTitlebarContainerView") else { continue }
      appliedDecorations = true

      view.wantsLayer = true
      view.layer?.backgroundColor = backgroundColor.cgColor
      view.layer?.isOpaque = false
      removeTitlebarGlass(from: view)

      for child in view.subviews {
        let childName = NSStringFromClass(type(of: child))

        if childName.contains("NSTitlebarBackgroundView")
          || childName.contains("NSTitlebarDecorationView")
        {
          child.isHidden = true
          continue
        }

        if childName.contains("NSTitlebarView") {
          child.wantsLayer = true
          child.layer?.backgroundColor = NSColor.clear.cgColor
          child.layer?.isOpaque = false
          continue
        }

        if childName.contains("NSVisualEffectView") {
          child.isHidden = true
        }
      }
    }

    return appliedDecorations
  }

  @MainActor
  private static func removeTitlebarGlass(from titlebarContainer: NSView) {
    for subview in titlebarContainer.subviews where subview.identifier == titlebarGlassIdentifier {
      subview.removeFromSuperview()
    }
  }

  @MainActor
  static func hideTitlebarDecoration(in window: NSWindow) {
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
  static func neutralizeTitlebarSafeArea(in window: NSWindow) {
    guard let contentView = window.contentView else { return }
    contentView.additionalSafeAreaInsets.top = 0
    contentView.additionalSafeAreaInsets.top = -contentView.safeAreaInsets.top
  }
}
