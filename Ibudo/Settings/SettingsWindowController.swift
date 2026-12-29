import AppKit
import IbudoAppShell
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
  let model: SettingsNavigationModel
  private let configuration: AppConfigurationOwner
  private let remoteServers: RemoteServersRuntime?
  private let routing: CommandRoutingRuntime?
  private weak var previousWindow: NSWindow?
  var didClose: (@MainActor () -> Void)?
  private var splitController: NSSplitViewController?
  private var sidebarController: SettingsSidebarController?
  private var sidebarItem: NSSplitViewItem?
  let titleField = NSTextField(labelWithString: "")
  private static let minimumHeight: CGFloat = 450
  private static let navigationIdentifier = NSToolbarItem.Identifier("settings.navigation")
  private static let titleIdentifier = NSToolbarItem.Identifier("settings.title")
  private static let reloadIdentifier = NSToolbarItem.Identifier("settings.reload")

  init(
    configuration: AppConfigurationOwner, remoteServers: RemoteServersRuntime? = nil,
    routing: CommandRoutingRuntime? = nil
  ) {
    self.configuration = configuration
    self.remoteServers = remoteServers
    self.routing = routing
    model = SettingsNavigationModel()
    let window = AuxiliaryPanel(
      contentRect: NSRect(x: 0, y: 0, width: 850, height: 640),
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
    window.titlebarAppearsTransparent = false
    window.titlebarSeparatorStyle = .automatic
    window.toolbarStyle = .unified
    window.identifier = NSUserInterfaceItemIdentifier("ibudo.settings")
    window.minSize = NSSize(width: 680, height: Self.minimumHeight)
    window.isReleasedWhenClosed = false
    // Tab reaches fields that appear after the window opens, such as those of a program's row.
    window.autorecalculatesKeyViewLoop = true
    super.init(window: window)
    applyTitleFont()
    // The toolbar title sits outside the window content that native refreshes walk.
    NotificationCenter.default.addObserver(
      forName: AppAppearanceState.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.applyTitleFont()
        self?.applySidebarWidth()
      }
    }
    titleField.textColor = .labelColor
    titleField.lineBreakMode = .byTruncatingTail
    titleField.setAccessibilityIdentifier("settings.title")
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
    model.keybindingFilter = .all
    model.keybindingSearch = ""
    installContent()
    previousWindow?.makeKeyAndOrderFront(nil)
    previousWindow = nil
    didClose?()
  }

  private func installContent() {
    guard let window else { return }
    let contentSize = window.contentView?.bounds.size ?? NSSize(width: 850, height: 640)
    let split = NSSplitViewController()
    split.splitView.isVertical = true
    split.splitView.dividerStyle = .thin
    let sidebar = SettingsSidebarController(navigation: model)
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    sidebarItem.allowsFullHeightLayout = true
    sidebarItem.canCollapse = false
    self.sidebarItem = sidebarItem
    let detail = NSHostingController(
      rootView: SettingsRootView(
        configuration: configuration, navigation: model, remoteServers: remoteServers,
        routing: routing)
        .background(SettingsWindowBackground()))
    detail.sizingOptions = []
    detail.sceneBridgingOptions = []
    let detailItem = NSSplitViewItem(viewController: detail)
    detailItem.minimumThickness = 430
    split.addSplitViewItem(sidebarItem)
    split.addSplitViewItem(detailItem)
    splitController = split
    sidebarController = sidebar
    window.contentViewController = split
    window.setContentSize(contentSize)
    applySidebarWidth()
    split.splitView.setPosition(IbudoTheme.scaled(230), ofDividerAt: 0)

    let toolbar = NSToolbar(identifier: "ibudo.settings.toolbar")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    window.toolbar = toolbar
    synchronizeNavigation()
  }

  /// The sidebar holds text, so its width follows the interface font size.
  private func applySidebarWidth() {
    guard let sidebarItem, let window else { return }
    sidebarItem.minimumThickness = IbudoTheme.scaled(210)
    sidebarItem.maximumThickness = IbudoTheme.scaled(280)
    // The detail pane keeps its 470 pt minimum in proportion, so larger text doesn't stack rows;
    // at the default size the window's minimum stays 680 pt.
    // Assign the whole size: `minSize` reads back taller than it was set, so changing only its
    // width would add to the height on every appearance change.
    window.minSize = NSSize(
      width: IbudoTheme.scaled(470) + sidebarItem.minimumThickness, height: Self.minimumHeight)
    // A larger size raises the minimum; widen an open window rather than squeeze the detail pane.
    if window.frame.width < window.minSize.width {
      var frame = window.frame
      frame.size.width = window.minSize.width
      window.setFrame(frame, display: true)
    }
  }

  private func applyTitleFont() {
    titleField.font = IbudoTheme.uiFont(size: 14, weight: .semibold)
    titleField.sizeToFit()
  }

  private func synchronizeNavigation() {
    window?.title = model.title
    titleField.stringValue = model.title
    titleField.sizeToFit()
    sidebarController?.synchronize()
    for item in window?.toolbar?.items ?? [] {
      if let group = item as? NSToolbarItemGroup,
        group.itemIdentifier == Self.navigationIdentifier
      {
        group.subitems[0].isEnabled = model.canGoBack
        group.subitems[1].isEnabled = model.canGoForward
      }
    }
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      .sidebarTrackingSeparator, Self.navigationIdentifier, Self.titleIdentifier, .flexibleSpace,
      Self.reloadIdentifier,
    ]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }

  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    if identifier == .sidebarTrackingSeparator, let splitController {
      return NSTrackingSeparatorToolbarItem(
        identifier: identifier, splitView: splitController.splitView, dividerIndex: 0)
    }
    if identifier == Self.navigationIdentifier {
      let group = NSToolbarItemGroup(
        itemIdentifier: identifier,
        images: [
          NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back")!,
          NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Forward")!,
        ], selectionMode: .momentary, labels: ["Back", "Forward"], target: self,
        action: #selector(navigate(_:)))
      group.label = "Navigation"
      group.isNavigational = true
      group.controlRepresentation = .expanded
      group.autovalidates = false
      for subitem in group.subitems { subitem.autovalidates = false }
      group.subitems[0].isEnabled = model.canGoBack
      group.subitems[1].isEnabled = model.canGoForward
      return group
    }
    if identifier == Self.titleIdentifier {
      let item = NSToolbarItem(itemIdentifier: identifier)
      item.view = titleField
      item.isBordered = false
      item.isNavigational = false
      return item
    }
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.target = self
    item.autovalidates = false
    switch identifier {
    case Self.reloadIdentifier:
      item.label = "Reload Files"
      item.image = NSImage(
        systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload Files")
      item.action = #selector(reloadFiles)
    default: return nil
    }
    item.toolTip = item.label
    return item
  }

  @objc private func navigate(_ sender: NSToolbarItemGroup) {
    if sender.selectedIndex == 0 { model.goBack() }
    if sender.selectedIndex == 1 { model.goForward() }
  }
  @objc private func reloadFiles() {
    Task { await configuration.reloadFiles(forceTerminalReload: true) }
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
