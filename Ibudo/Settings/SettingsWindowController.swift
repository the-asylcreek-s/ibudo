import AppKit
import IbudoAppShell
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
  let model: SettingsNavigationModel
  private let configuration: AppConfigurationOwner
  private let remoteServers: RemoteServersRuntime?
  private let routing: CommandRoutingRuntime?
  private weak var previousWindow: NSWindow?
  var didClose: (@MainActor () -> Void)?
  private(set) var sidebarController: SettingsSidebarController?
  private static let minimumHeight: CGFloat = 450

  init(
    configuration: AppConfigurationOwner, remoteServers: RemoteServersRuntime? = nil,
    routing: CommandRoutingRuntime? = nil
  ) {
    self.configuration = configuration
    self.remoteServers = remoteServers
    self.routing = routing
    model = SettingsNavigationModel()
    let window = AuxiliaryPanel(
      contentRect: NSRect(x: 0, y: 0, width: 850, height: 700),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isFloatingPanel = true
    window.level = .floating
    window.hidesOnDeactivate = true
    window.becomesKeyOnlyIfNeeded = false
    window.title = model.title
    window.titleVisibility = .hidden
    window.isOpaque = false
    window.backgroundColor = .clear
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    // Empty: it makes the title bar tall enough to line its buttons up with the page title.
    window.toolbar = NSToolbar()
    window.toolbarStyle = .unified
    window.identifier = NSUserInterfaceItemIdentifier("ibudo.settings")
    window.minSize = NSSize(width: 680, height: Self.minimumHeight)
    window.isReleasedWhenClosed = false
    // Tab reaches fields that appear after the window opens, such as those of a program's row.
    window.autorecalculatesKeyViewLoop = true
    super.init(window: window)
    NotificationCenter.default.addObserver(
      forName: AppAppearanceState.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.applyMinimumWidth() }
    }
    model.window = window
    window.delegate = self
    model.changed = { [weak self] in self?.synchronizeNavigation() }
    installContent()
    window.center()
  }

  required init?(coder: NSCoder) { nil }

  func present(addServer: Bool = false, showsServers: Bool = false) {
    let previous = NSApp.keyWindowExceptPopup ?? NSApp.mainWindow
    if !Self.owns(previous) { previousWindow = previous }
    if window?.isVisible == false { model.reopenThemePicker() }
    model.isWindowOpen = true
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if addServer || showsServers { model.select(SettingsNavigationModel.serversCategory) }
    if addServer { model.showsAddServer = true }
  }

  func windowDidResignKey(_ notification: Notification) {
    model.keybindingsEditor?.cancel()
  }

  func windowWillClose(_ notification: Notification) {
    model.keybindingsEditor?.leave()
    configuration.cancelPreview()
    model.drafts.removeAll()
    model.closeProgram()
    model.showsAddServer = false
    model.isWindowOpen = false
    model.keybindingFilter = .all
    model.keybindingSearch = ""
    installContent()
    previousWindow?.makeKeyAndOrderFront(nil)
    previousWindow = nil
    didClose?()
  }

  private func installContent() {
    guard let window else { return }
    let size = window.contentView?.bounds.size ?? NSSize(width: 850, height: 700)
    let sidebar = SettingsSidebarController(navigation: model)
    let content = NSHostingController(
      rootView: SettingsWindowContent(
        configuration: configuration, navigation: model, remoteServers: remoteServers,
        routing: routing, sidebar: sidebar))
    content.sizingOptions = []
    content.sceneBridgingOptions = []
    // The content leaves the title bar's height free itself, so pages stop below their title.
    content.safeAreaRegions = []
    // A hosting view that is itself the content view resizes the window to its content.
    let container = NSViewController()
    container.view = NSView(frame: NSRect(origin: .zero, size: size))
    content.view.frame = container.view.bounds
    content.view.autoresizingMask = [.width, .height]
    container.addChild(content)
    container.view.addSubview(content.view)
    sidebarController = sidebar
    window.contentViewController = container
    window.setContentSize(size)
    applyMinimumWidth()
    synchronizeNavigation()
  }

  /// The window holds text, so its minimum width follows the interface font size.
  private func applyMinimumWidth() {
    guard let window else { return }
    // Assign the whole size: `minSize` reads back taller than it was set, so changing only its
    // width would add to the height on every appearance change.
    window.minSize = NSSize(
      width: IbudoTheme.scaled(470) + SettingsWindowContent.sidebarWidth,
      height: Self.minimumHeight)
    // A larger size raises the minimum; widen an open window rather than squeeze the page.
    if window.frame.width < window.minSize.width {
      var frame = window.frame
      frame.size.width = window.minSize.width
      window.setFrame(frame, display: true)
    }
  }

  private func synchronizeNavigation() {
    window?.title = model.title
    sidebarController?.synchronize()
  }

  static func owns(_ window: NSWindow?) -> Bool { window is AuxiliaryPanel }
}

/// The Settings and About windows. While one is key, the app's own shortcuts stay off.
final class AuxiliaryPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "w"
    {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
