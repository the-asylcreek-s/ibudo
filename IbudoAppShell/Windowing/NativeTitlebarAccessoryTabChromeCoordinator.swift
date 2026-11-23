import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

let nativeTitlebarToolbarIdentifier = NSToolbar.Identifier(
  "com.ibudo.native.titlebar.toolbar"
)
let nativeTitlebarTitleItemIdentifier = NSToolbarItem.Identifier(
  "com.ibudo.native.titlebar.title"
)
private let nativeTabStripTopPadding: CGFloat = 5
private let nativeTitlebarSideTabStripWidthRatio: CGFloat = 0.95

private struct AppManagedTitlebarAccessoryRenderConfiguration {
  let workspaceSwitcherModel: @MainActor () -> WorkspaceSwitcherModel
  let workspaceTabStripModel: @MainActor () -> WorkspaceTabStripModel
  let workspaceGraphID: @MainActor () -> UUID?
  let dispatchRemoteWorkspaceAction:
    (@MainActor (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)?
  let dispatchWorkspaceAction:
    @MainActor (
      ActionRequest,
      ActionDispatchConfirmation
    ) -> ActionDispatchResult
  let dispatchWorkspaceTabAction: @MainActor (ActionRequest) -> ActionDispatchResult
  let onDragCancelled: @MainActor (WorkspaceID, WorkspaceTabDragCancellation) -> Void
}

@MainActor
final class AppManagedTitlebarAccessoryTabChromeCoordinator {
  private weak var window: NSWindow?
  private let recorder: AppLifecycleRecording
  private let accessoryController = NSTitlebarAccessoryViewController()
  private var hostingView: NSHostingView<TitlebarWorkspaceNavigationView>?
  private var renderedRootView: TitlebarWorkspaceNavigationView?
  private var renderConfiguration: AppManagedTitlebarAccessoryRenderConfiguration?
  private var notificationObservers: [NSObjectProtocol] = []
  private let windowIdentifier: ObjectIdentifier
  private var isInvalidated = false
  private var isInstalled = false

  init(window: NSWindow, recorder: AppLifecycleRecording) {
    self.window = window
    self.recorder = recorder
    self.windowIdentifier = ObjectIdentifier(window)
    installWindowObservers(for: window)
  }

  func apply(
    title: String,
    backgroundColor: NSColor,
    workspaceSwitcherModel: @escaping @MainActor () -> WorkspaceSwitcherModel,
    workspaceTabStripModel: @escaping @MainActor () -> WorkspaceTabStripModel,
    workspaceGraphID: @escaping @MainActor () -> UUID? = { nil },
    dispatchRemoteWorkspaceAction:
      (@MainActor (WorkspaceSwitcherAction, ActionDispatchConfirmation) -> ActionDispatchResult)? =
      nil,
    dispatchWorkspaceAction:
      @escaping @MainActor (
        ActionRequest,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult,
    dispatchWorkspaceTabAction: @escaping @MainActor (ActionRequest) -> ActionDispatchResult,
    onDragCancelled: @escaping @MainActor (WorkspaceID, WorkspaceTabDragCancellation) -> Void = {
      _, _ in
    }
  ) {
    guard !isInvalidated else { return }
    guard let window else {
      recorder.record(.warning("window_appearance_missing_window"))
      return
    }

    renderConfiguration = AppManagedTitlebarAccessoryRenderConfiguration(
      workspaceSwitcherModel: workspaceSwitcherModel,
      workspaceTabStripModel: workspaceTabStripModel,
      workspaceGraphID: workspaceGraphID,
      dispatchRemoteWorkspaceAction: dispatchRemoteWorkspaceAction,
      dispatchWorkspaceAction: dispatchWorkspaceAction,
      dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
      onDragCancelled: onDragCancelled
    )

    window.title = title
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.styleMask.remove(.fullSizeContentView)
    window.titlebarSeparatorStyle = .none
    window.tabbingMode = .disallowed

    if window.toolbar?.identifier == nativeTitlebarToolbarIdentifier {
      window.toolbar = nil
    }
    window.toolbarStyle = .automatic

    _ = WindowAppearanceController.applyNativeTitlebarDecorations(
      to: window,
      backgroundColor: backgroundColor
    )

    refreshHostedRoot(in: window)
  }

  func refresh() {
    guard !isInvalidated else { return }
    guard let window else {
      recorder.record(.warning("window_appearance_missing_window"))
      return
    }
    refreshHostedRoot(in: window)
  }

  func refreshAppearance() {
    guard !isInvalidated, let window else { return }
    _ = WindowAppearanceController.applyNativeTitlebarDecorations(
      to: window, backgroundColor: IbudoTheme.nsBackgroundSurface)
    refreshHostedRoot(in: window)
  }

  private func refreshHostedRoot(in window: NSWindow) {
    guard let renderConfiguration else { return }

    let rootView = TitlebarWorkspaceNavigationView(
      workspaceSwitcherModel: renderConfiguration.workspaceSwitcherModel(),
      workspaceTabStripModel: renderConfiguration.workspaceTabStripModel(),
      dispatchWorkspaceAction: renderConfiguration.dispatchWorkspaceAction,
      dispatchWorkspaceTabAction: renderConfiguration.dispatchWorkspaceTabAction,
      workspaceGraphID: renderConfiguration.workspaceGraphID(),
      dispatchRemoteWorkspaceAction: renderConfiguration.dispatchRemoteWorkspaceAction,
      onDragCancelled: renderConfiguration.onDragCancelled
    )

    if let hostingView {
      hostingView.rootView = rootView
    } else {
      let hostingView = NSHostingView(rootView: rootView)
      self.hostingView = hostingView
      accessoryController.layoutAttribute = .left
      accessoryController.view = hostingView
    }
    updateTitlebarSideTabStripSize(
      for: window,
      workspaceSwitcherModel: rootView.workspaceSwitcherModel,
      workspaceTabStripModel: rootView.workspaceTabStripModel
    )
    renderedRootView = rootView

    if !isInstalled {
      window.addTitlebarAccessoryViewController(accessoryController)
      isInstalled = true
    }
  }

  func invalidate() {
    guard !isInvalidated else { return }
    isInvalidated = true
    notificationObservers.forEach(NotificationCenter.default.removeObserver)
    notificationObservers.removeAll()

    guard isInstalled, let window else { return }
    if let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessoryController) {
      window.removeTitlebarAccessoryViewController(at: index)
    }
    hostingView = nil
    renderedRootView = nil
    renderConfiguration = nil
    isInstalled = false
  }

  func isAttached(to window: NSWindow) -> Bool {
    self.window === window
  }

  private func installWindowObservers(for window: NSWindow) {
    notificationObservers = [
      NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { [weak self] in
          guard let self else { return }
          WindowAppearanceController.removeAppManagedTitlebarAccessoryCoordinator(
            forWindowID: self.windowIdentifier
          )
        }
      },
      NotificationCenter.default.addObserver(
        forName: NSWindow.didResizeNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { [weak self] in
          guard let self, let window = self.window else { return }
          guard let rootView = self.renderedRootView else { return }
          self.updateTitlebarSideTabStripSize(
            for: window,
            workspaceSwitcherModel: rootView.workspaceSwitcherModel,
            workspaceTabStripModel: rootView.workspaceTabStripModel
          )
        }
      },
      NotificationCenter.default.addObserver(
        forName: NSWindow.didEndLiveResizeNotification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { [weak self] in
          guard let self, let window = self.window else { return }
          guard let rootView = self.renderedRootView else { return }
          self.updateTitlebarSideTabStripSize(
            for: window,
            workspaceSwitcherModel: rootView.workspaceSwitcherModel,
            workspaceTabStripModel: rootView.workspaceTabStripModel
          )
        }
      },
    ]
  }

  private func updateTitlebarSideTabStripSize(
    for window: NSWindow,
    workspaceSwitcherModel: WorkspaceSwitcherModel,
    workspaceTabStripModel: WorkspaceTabStripModel
  ) {
    let size = Self.titlebarSideTabStripSize(
      for: window,
      workspaceSwitcherModel: workspaceSwitcherModel,
      workspaceTabStripModel: workspaceTabStripModel
    )
    hostingView?.frame.size = size
    accessoryController.preferredContentSize = size
  }

  private static func titlebarSideTabStripSize(
    for window: NSWindow,
    workspaceSwitcherModel: WorkspaceSwitcherModel,
    workspaceTabStripModel: WorkspaceTabStripModel
  ) -> NSSize {
    let maximumWidth = floor(window.frame.width * nativeTitlebarSideTabStripWidthRatio)
    let contentWidth = AppChromeStyle.titlebarAccessoryWidth(
      workspaceSwitcherModel: workspaceSwitcherModel,
      workspaceTabStripModel: workspaceTabStripModel,
      maximumWidth: maximumWidth
    )

    return NSSize(
      width: contentWidth,
      height: AppChromeStyle.tabStripHeight
    )
  }
}

@MainActor
final class NativeTitlebarTabChromeCoordinator: NSObject, NSToolbarDelegate {
  private weak var window: NSWindow?
  private let recorder: AppLifecycleRecording
  private let titleModel: TitlebarTitleItemModel
  private let titleHost: ClickThroughTitlebarHostingView<TitlebarTitleItem>
  private var nativeTabBarResyncWorkItem: DispatchWorkItem?
  private var nativeTabBarResyncGeneration = 0
  private var notificationObservers: [NSObjectProtocol] = []
  private var tabBarFrameObserver: NSObjectProtocol?
  private var activeConstraints: [NSLayoutConstraint] = []
  private var observedTabBar: NSView?
  private var backgroundColor: NSColor = IbudoTheme.nsBackgroundSurface
  private var isInvalidated = false
  private var recordedUnavailableNativeChrome = false
  private var recordedUnavailableAccessoryChrome = false
  private let windowIdentifier: ObjectIdentifier
  var onNativeTabCreateRequested: (@MainActor () -> Void)?

  init(
    window: NSWindow,
    recorder: AppLifecycleRecording,
    onNativeTabCreateRequested: (@MainActor () -> Void)?
  ) {
    self.window = window
    self.recorder = recorder
    self.onNativeTabCreateRequested = onNativeTabCreateRequested
    self.titleModel = TitlebarTitleItemModel(title: window.title, hasTabBar: false)
    self.titleHost = ClickThroughTitlebarHostingView(rootView: TitlebarTitleItem(model: titleModel))
    self.windowIdentifier = ObjectIdentifier(window)
    super.init()

    configureToolbar(for: window)
    installWindowObservers(for: window)
    requestNativeTabBarResync()

    apply(title: window.title, backgroundColor: IbudoTheme.nsBackgroundSurface)
  }

  func invalidate() {
    guard !isInvalidated else { return }
    isInvalidated = true

    nativeTabBarResyncWorkItem?.cancel()
    nativeTabBarResyncWorkItem = nil
    removeTabBarFrameObserver()
    deactivateTabBarConstraints()

    if let toolbar = window?.toolbar,
      toolbar.identifier == nativeTitlebarToolbarIdentifier,
      toolbar.delegate === self
    {
      toolbar.delegate = nil
    }

    notificationObservers.forEach(NotificationCenter.default.removeObserver)
    notificationObservers.removeAll()
  }

  func isAttached(to window: NSWindow) -> Bool {
    self.window === window
  }

  func apply(title: String, backgroundColor: NSColor) {
    guard !isInvalidated else { return }
    guard let window else {
      recorder.record(.warning("window_appearance_missing_window"))
      return
    }

    self.backgroundColor = backgroundColor
    titleModel.title = title
    titleModel.hasTabBar = isTabbedWindow(window)

    window.title = title
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.styleMask.remove(.fullSizeContentView)
    window.tabbingMode = .preferred
    window.titlebarSeparatorStyle = .none
    window.toolbarStyle = .unifiedCompact
    configureToolbar(for: window)
    window.toolbar?.validateVisibleItems()

    applyCurrentState()

    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, !self.isInvalidated, let window else { return }
      window.tabbingMode = .automatic
      self.applyNativeTitlebarDecorations(to: window, backgroundColor: backgroundColor)
      self.applyCurrentState()
    }
  }

  func refreshAppearance() {
    guard !isInvalidated else { return }
    backgroundColor = IbudoTheme.nsBackgroundSurface
    applyCurrentState()
  }

  private func installWindowObservers(for window: NSWindow) {
    let notifications: [Notification.Name] = [
      NSWindow.willCloseNotification,
      NSWindow.didBecomeMainNotification,
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResizeNotification,
      NSWindow.didMoveNotification,
    ]

    notificationObservers = notifications.map { notification in
      let closesWindow = notification == NSWindow.willCloseNotification
      return NotificationCenter.default.addObserver(
        forName: notification,
        object: window,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { [weak self] in
          guard let self else { return }
          if closesWindow {
            WindowAppearanceController.removeNativeTitlebarCoordinator(
              forWindowID: self.windowIdentifier
            )
            return
          }

          self.applyCurrentState()
        }
      }
    }
  }

  private func applyCurrentState() {
    guard !isInvalidated else { return }
    guard let window else { return }
    titleModel.hasTabBar = isTabbedWindow(window)
    applyNativeTitlebarDecorations(to: window, backgroundColor: backgroundColor)
    relocateNativeTabAccessory(in: window)
    requestNativeTabBarResync()
  }

  private func requestNativeTabBarResync() {
    nativeTabBarResyncGeneration += 1
    let generation = nativeTabBarResyncGeneration
    scheduleNativeTabBarResync(generation: generation, delayIndex: 0)
  }

  private func scheduleNativeTabBarResync(generation: Int, delayIndex: Int) {
    guard delayIndex < WindowAppearanceController.nativeTabBarResyncDelays.count else { return }

    nativeTabBarResyncWorkItem?.cancel()

    let workItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      guard !self.isInvalidated else { return }
      guard self.window != nil else { return }
      guard generation == self.nativeTabBarResyncGeneration else { return }
      self.applyCurrentStateWithoutResync()
      self.nativeTabBarResyncWorkItem = nil
      self.scheduleNativeTabBarResync(
        generation: generation,
        delayIndex: delayIndex + 1
      )
    }
    nativeTabBarResyncWorkItem = workItem
    let delay = WindowAppearanceController.nativeTabBarResyncDelays[delayIndex]
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  private func applyCurrentStateWithoutResync() {
    guard !isInvalidated else { return }
    guard let window else { return }
    titleModel.hasTabBar = isTabbedWindow(window)
    applyNativeTitlebarDecorations(to: window, backgroundColor: backgroundColor)
    relocateNativeTabAccessory(in: window)
  }

  private func configureToolbar(for window: NSWindow) {
    let toolbar =
      (window.toolbar?.identifier == nativeTitlebarToolbarIdentifier)
      ? window.toolbar!
      : NSToolbar(identifier: nativeTitlebarToolbarIdentifier)

    toolbar.delegate = self
    toolbar.centeredItemIdentifiers = [nativeTitlebarTitleItemIdentifier]
    toolbar.allowsUserCustomization = false
    toolbar.autosavesConfiguration = false

    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
  }

  private func applyNativeTitlebarDecorations(to window: NSWindow, backgroundColor: NSColor) {
    guard
      WindowAppearanceController.applyNativeTitlebarDecorations(
        to: window,
        backgroundColor: backgroundColor
      )
    else {
      recordUnavailableNativeChrome()
      return
    }
  }

  private func relocateNativeTabAccessory(in window: NSWindow) {
    guard isTabbedWindow(window) else {
      deactivateTabBarConstraints()
      removeTabBarFrameObserver()
      return
    }

    guard let titlebarView = window.titlebarView,
      let toolbarView = titlebarView.firstDescendant(containingClassName: "NSToolbarView"),
      let tabBar = titlebarView.firstDescendant(containingClassName: "NSTabBar"),
      let clipView = tabBar.firstSuperview(containingClassName: "NSTitlebarAccessoryClipView"),
      let accessoryView = clipView.subviews.first
    else {
      recordUnavailableAccessoryChrome()
      return
    }

    for controller in window.titlebarAccessoryViewControllers
    where controller.view === accessoryView {
      controller.layoutAttribute = .right
    }

    applyBackground(to: titlebarView)
    applyBackground(to: toolbarView)
    applyBackground(to: clipView)
    applyBackground(to: accessoryView)
    tabBar.wantsLayer = true
    Self.applyTabTitleFont(in: tabBar)

    let leftPadding = trafficLightPadding(for: window)
    let existingSignature =
      activeConstraints.map(\.isActive).allSatisfy { $0 }
      && observedTabBar === tabBar
      && abs((activeConstraints.first?.constant ?? -1) - leftPadding) < 0.5

    if !existingSignature {
      deactivateTabBarConstraints()

      clipView.translatesAutoresizingMaskIntoConstraints = false
      accessoryView.translatesAutoresizingMaskIntoConstraints = false

      activeConstraints = [
        clipView.leftAnchor.constraint(equalTo: toolbarView.leftAnchor, constant: leftPadding),
        clipView.rightAnchor.constraint(equalTo: toolbarView.rightAnchor),
        clipView.topAnchor.constraint(
          equalTo: toolbarView.topAnchor, constant: nativeTabStripTopPadding),
        clipView.heightAnchor.constraint(equalTo: toolbarView.heightAnchor),
        accessoryView.leftAnchor.constraint(equalTo: clipView.leftAnchor),
        accessoryView.rightAnchor.constraint(equalTo: clipView.rightAnchor),
        accessoryView.topAnchor.constraint(equalTo: clipView.topAnchor),
        accessoryView.heightAnchor.constraint(equalTo: clipView.heightAnchor),
      ]
      NSLayoutConstraint.activate(activeConstraints)
    }

    observedTabBar = tabBar
    installTabBarFrameObserver(tabBar)
    titleModel.hasTabBar = true
    clipView.needsLayout = true
    accessoryView.needsLayout = true
    toolbarView.needsLayout = true
  }

  private func deactivateTabBarConstraints() {
    NSLayoutConstraint.deactivate(activeConstraints)
    activeConstraints.removeAll()
    observedTabBar = nil
  }

  private func installTabBarFrameObserver(_ tabBar: NSView) {
    guard observedTabBar !== tabBar || tabBarFrameObserver == nil else { return }

    removeTabBarFrameObserver()
    tabBar.postsFrameChangedNotifications = true
    tabBarFrameObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification,
      object: tabBar,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { [weak self] in
        guard let self, !self.isInvalidated else { return }
        self.removeTabBarFrameObserver()
        DispatchQueue.main.async { [weak self] in
          self?.applyCurrentState()
        }
      }
    }
  }

  private func removeTabBarFrameObserver() {
    if let tabBarFrameObserver {
      NotificationCenter.default.removeObserver(tabBarFrameObserver)
      self.tabBarFrameObserver = nil
    }
  }

  private func recordUnavailableNativeChrome() {
    guard !recordedUnavailableNativeChrome else { return }
    recordedUnavailableNativeChrome = true
    recorder.record(.warning("window_appearance_tab_chrome_unavailable"))
  }

  private func recordUnavailableAccessoryChrome() {
    guard !recordedUnavailableAccessoryChrome else { return }
    recordedUnavailableAccessoryChrome = true
    recorder.record(.warning("window_appearance_tab_accessory_unavailable"))
  }

  private func isTabbedWindow(_ window: NSWindow) -> Bool {
    if let tabbedWindows = window.tabbedWindows, !tabbedWindows.isEmpty {
      return tabbedWindows.count > 1
    }

    if (window.tabGroup?.windows.count ?? 1) > 1 {
      return true
    }

    if let tabGroup = window.tabGroup {
      return tabGroup.isTabBarVisible
    }

    return false
  }

  private func trafficLightPadding(for window: NSWindow) -> CGFloat {
    let buttons = [
      window.standardWindowButton(.closeButton),
      window.standardWindowButton(.miniaturizeButton),
      window.standardWindowButton(.zoomButton),
    ].compactMap { $0 }.filter { !$0.isHidden && !$0.isHiddenOrHasHiddenAncestor }

    guard !buttons.isEmpty else { return 0 }
    let maxX = buttons.map(\.frame.maxX).max() ?? 70
    return max(70, maxX + 12)
  }

  private func applyBackground(to view: NSView) {
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.clear.cgColor
    view.layer?.isOpaque = false
  }

  static func applyTabTitleFont(in view: NSView) {
    if let control = view as? NSControl {
      control.font = IbudoTheme.uiFont(size: 13, weight: .medium)
      control.cell?.font = control.font
    }

    for subview in view.subviews {
      applyTabTitleFont(in: subview)
    }
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, nativeTitlebarTitleItemIdentifier, .flexibleSpace]
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, nativeTitlebarTitleItemIdentifier, .flexibleSpace]
  }

  func toolbar(
    _ toolbar: NSToolbar,
    itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    guard itemIdentifier == nativeTitlebarTitleItemIdentifier else {
      return NSToolbarItem(itemIdentifier: itemIdentifier)
    }

    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    item.view = titleHost
    item.view?.setContentCompressionResistancePriority(.required, for: .horizontal)
    item.visibilityPriority = .user
    item.isEnabled = false
    item.isBordered = false
    return item
  }
}

final class TitlebarTitleItemModel: ObservableObject {
  @Published var title: String
  @Published var hasTabBar: Bool

  init(title: String, hasTabBar: Bool) {
    self.title = title
    self.hasTabBar = hasTabBar
  }
}

struct TitlebarTitleItem: View {
  @ObservedObject var model: TitlebarTitleItemModel

  var body: some View {
    Group {
      if model.hasTabBar {
        Color.clear.frame(width: 1, height: 1)
      } else {
        Text(model.title)
          .font(IbudoTheme.swiftUIFont(size: 13, weight: .medium))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .greatestFiniteMagnitude, alignment: .center)
      }
    }
  }
}

private final class ClickThroughTitlebarHostingView<Content: View>: NSHostingView<Content> {
  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}

@MainActor
extension NSWindow {
  fileprivate var titlebarView: NSView? {
    contentView?.superview?.firstDescendant(containingClassName: "NSTitlebarView")
  }
}

extension NSView {
  fileprivate var isHiddenOrHasHiddenAncestor: Bool {
    if isHidden { return true }
    return superview?.isHiddenOrHasHiddenAncestor ?? false
  }

  fileprivate func firstDescendant(containingClassName className: String) -> NSView? {
    for subview in subviews {
      if NSStringFromClass(type(of: subview)).contains(className) {
        return subview
      }

      if let descendant = subview.firstDescendant(containingClassName: className) {
        return descendant
      }
    }

    return nil
  }

  fileprivate func firstSuperview(containingClassName className: String) -> NSView? {
    guard let superview else { return nil }
    if NSStringFromClass(type(of: superview)).contains(className) {
      return superview
    }
    return superview.firstSuperview(containingClassName: className)
  }
}
