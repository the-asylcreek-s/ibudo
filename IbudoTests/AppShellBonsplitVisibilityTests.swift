import AppKit
@testable import Bonsplit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitVisibilityTests: XCTestCase {
  func testReusedHostSwitchesControllerWithoutForcedLayout() throws {
    let model = try VisibilityFixture()
    let host = NSHostingView(rootView: VisibilityShell(model: model))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    naturalUpdates(until: { self.isCurrentEditorVisible(model, in: host) })
    try assertVisible(model, in: host, phase: "reused host initial")

    // Production swaps the controller inside one retained native host. Do not resize
    // or force layout: either can repair the stale environment after the switch.
    for iteration in 0..<40 {
      let next = (iteration + 1) % 2
      model.controllers[next].selectTab(model.changes[next])
      model.controllers[next].selectTab(model.terminals[next])
      if iteration.isMultiple(of: 2) {
        let previous = model.selected
        model.controllers[next].isInteractive = true
        model.selected = next
        model.controllers[previous].isInteractive = false
      } else {
        model.select(next)
      }
      naturalUpdates(until: { self.isCurrentEditorVisible(model, in: host) })
      try assertVisible(model, in: host, phase: "reused host switch \(iteration)")
    }
  }

  func testPaneOwnershipDoesNotFollowStaleInheritedController() throws {
    let model = try VisibilityFixture()
    model.select(1)
    let owner = model.controllers[1]
    let staleController = model.controllers[0].internalController
    // Recreate the observed SwiftUI update inputs: the new owner's node arrives
    // while the retained host's inherited environment still names the old owner.
    let root = SplitNodeView(
      bonsplitController: owner,
      node: owner.internalController.rootNode,
      contentBuilder: { tab, _ in
        VisibilityEditor(editor: model.editors[TabID(id: tab.id)]!)
      },
      emptyPaneBuilder: { _ in Color.clear },
      appearance: owner.configuration.appearance)
      .environment(staleController)
      .environment(model.controllers[0])
    let host = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    naturalUpdates()
    try assertVisible(model, in: host, phase: "current pane with stale inherited controller")
  }

  func testNestedSplitOwnershipDoesNotFollowStaleInheritedController() throws {
    let model = try VisibilityFixture()
    model.select(1)
    let owner = model.controllers[1]
    let originalPane = try XCTUnwrap(owner.allPaneIds.first)
    _ = try XCTUnwrap(owner.splitPane(originalPane, orientation: .horizontal))
    _ = try XCTUnwrap(owner.splitPane(originalPane, orientation: .vertical))
    let root = SplitNodeView(
      bonsplitController: owner,
      node: owner.internalController.rootNode,
      contentBuilder: { tab, _ in
        model.editors[TabID(id: tab.id)].map { AnyView(VisibilityEditor(editor: $0)) }
          ?? AnyView(Color.clear)
      },
      emptyPaneBuilder: { _ in Color.clear },
      appearance: owner.configuration.appearance,
      enableAnimations: false)
      .environment(model.controllers[0].internalController)
      .environment(model.controllers[0])
    let host = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    naturalUpdates()
    let splits = descendants(host).compactMap { $0 as? NSSplitView }
    XCTAssertEqual(splits.count, 2)
    for split in splits {
      XCTAssertFalse(split.isHiddenOrHasHiddenAncestor)
      XCTAssertGreaterThan(split.visibleRect.width, 100)
      XCTAssertGreaterThan(split.visibleRect.height, 100)
      XCTAssertEqual(split.arrangedSubviews.count, 2)
    }
    let editor = try XCTUnwrap(model.editors[model.terminals[1]])
    XCTAssertTrue(editor.isDescendant(of: host))
    XCTAssertFalse(editor.isHiddenOrHasHiddenAncestor)
    XCTAssertGreaterThan(editor.visibleRect.width, 100)
    XCTAssertGreaterThan(editor.visibleRect.height, 100)
  }

  func testTabActionUsesExplicitOwnerWithStaleInheritedController() throws {
    let owner = BonsplitController()
    let staleOwner = BonsplitController()
    let pane = try XCTUnwrap(owner.internalController.rootNode.allPanes.first)
    let ownerSpy = VisibilityNewTabDelegate()
    let staleSpy = VisibilityNewTabDelegate()
    owner.delegate = ownerSpy
    staleOwner.delegate = staleSpy
    let host = NSHostingView(
      rootView: TabBarView(controller: owner, pane: pane, isFocused: true, showSplitButtons: false)
        .environment(staleOwner)
        .environment(staleOwner.internalController))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 60),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    naturalUpdates()
    let point = host.convert(NSPoint(x: host.bounds.maxX - 12, y: host.bounds.midY), to: nil)
    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown, location: point, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
    NSApp.sendEvent(event)
    XCTAssertEqual(ownerSpy.requestedPane, pane.id)
    XCTAssertNil(staleSpy.requestedPane)
  }

  func testSinglePaneSurvivesWorkspaceSidebarAndAttachmentTransitions() throws {
    let model = try VisibilityFixture()
    let host = NSHostingView(rootView: VisibilityShell(model: model))
    host.frame = .zero
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    settle(host, until: { self.isCurrentEditorVisible(model, in: host) })
    try assertVisible(model, in: host, phase: "initial zero-to-window")

    for iteration in 0..<8 {
      model.select((iteration + 1) % 2)
      model.sidebarPresented = iteration.isMultiple(of: 2)
      window.setContentSize(NSSize(width: iteration.isMultiple(of: 2) ? 900 : 650, height: 500))
      settle(host, until: { self.isCurrentEditorVisible(model, in: host) })
      try assertVisible(model, in: host, phase: "switch \(iteration)")
    }

    model.select(1)
    model.sidebarPresented = true
    settle(host, until: { self.isCurrentEditorVisible(model, in: host) })
    XCTAssertTrue(model.controllers[1].closeTab(model.changes[1]))
    settle(host, until: { self.isCurrentEditorVisible(model, in: host) })
    try assertVisible(model, in: host, phase: "close nonselected Changes")
    XCTAssertEqual(model.controllers[1].allPaneIds.count, 1)
    XCTAssertEqual(model.controllers[1].allTabIds, [model.terminals[1]])

    window.contentView = NSView()
    host.frame = .zero
    model.select(0)
    model.sidebarPresented = false
    settle(host)
    model.select(1)
    model.sidebarPresented = true
    window.contentView = host
    window.setContentSize(NSSize(width: 1100, height: 650))
    settle(host, until: { self.isCurrentEditorVisible(model, in: host) })
    try assertVisible(model, in: host, phase: "reattach from zero")
  }

  func testSplitCollapseThenCloseChangesKeepsSinglePaneVisible() throws {
    let model = try VisibilityFixture()
    model.select(1)
    let host = NSHostingView(rootView: VisibilityShell(model: model))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    settle(host)
    try assertVisible(model, in: host, phase: "before split")
    let controller = model.controllers[1]
    let newPane = try XCTUnwrap(controller.splitPane(orientation: .vertical))
    settle(host)
    XCTAssertEqual(controller.allPaneIds.count, 2)
    XCTAssertTrue(controller.closePane(newPane))
    settle(host)
    XCTAssertEqual(controller.allPaneIds.count, 1)
    try assertVisible(model, in: host, phase: "collapsed split")
    XCTAssertTrue(controller.closeTab(model.changes[1]))
    model.select(0)
    settle(host)
    model.select(1)
    settle(host)
    try assertVisible(model, in: host, phase: "closed Changes after collapse and switch")
  }

  /// An animated update keeps the replaced pane area in the window for a moment. If that copy also
  /// builds the next Mac's pane, it takes the terminal and the visible pane stays blank until it leaves.
  func testReplacedPaneAreaDoesNotBuildTheNextMacsPane() {
    let model = MacSwitchFixture()
    let host = NSHostingView(rootView: MacSwitchShell(model: model))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    naturalUpdates()
    XCTAssertEqual(model.built, ["pane-0"])

    withAnimation { model.selected = 1 }
    naturalUpdates()

    XCTAssertEqual(model.built, ["pane-0", "pane-1"])
  }

  private func naturalUpdates(until ready: (() -> Bool)? = nil) {
    let deadline = Date().addingTimeInterval(0.15)
    guard let ready else {
      RunLoop.current.run(until: deadline)
      return
    }
    repeat {
      RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    } while !ready() && Date() < deadline
  }

  private func settle(_ host: NSView, until ready: (() -> Bool)? = nil) {
    for _ in 0..<5 {
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.005))
      if ready?() == true { return }
    }
  }

  private func isCurrentEditorVisible(_ model: VisibilityFixture, in host: NSView) -> Bool {
    guard let editor = model.editors[model.terminals[model.selected]] else { return false }
    let containers = descendants(host).filter {
      String(describing: type(of: $0)).contains("PaneDragContainerView")
    }
    guard let container = containers.first, let child = container.subviews.first else { return false }
    return !container.isHiddenOrHasHiddenAncestor
      && !child.isHiddenOrHasHiddenAncestor
      && container.visibleRect.width > 100
      && container.visibleRect.height > 100
      && abs(child.frame.width - container.bounds.width) <= 1
      && abs(child.frame.height - container.bounds.height) <= 1
      && editor.isDescendant(of: child)
      && editor.window != nil
      && !editor.isHiddenOrHasHiddenAncestor
      && editor.visibleRect.width > 100
      && editor.visibleRect.height > 100
  }

  private func assertVisible(_ model: VisibilityFixture, in host: NSView, phase: String) throws {
    let controller = model.controllers[model.selected]
    let pane = try XCTUnwrap(controller.allPaneIds.first)
    XCTAssertEqual(controller.selectedTab(inPane: pane)?.id, model.terminals[model.selected], phase)
    let containers = descendants(host).filter {
      String(describing: type(of: $0)).contains("PaneDragContainerView")
    }
    let container = try XCTUnwrap(containers.first, "\(phase): no single-pane container")
    let child = try XCTUnwrap(container.subviews.first, "\(phase): no pane hosting child")
    let editor = try XCTUnwrap(model.editors[model.terminals[model.selected]])
    print("Visibility \(phase): container=\(container.frame) hidden=\(container.isHiddenOrHasHiddenAncestor) child=\(child.frame) editor=\(editor.frame) attached=\(editor.window != nil)")
    XCTAssertFalse(container.isHiddenOrHasHiddenAncestor, phase)
    XCTAssertFalse(child.isHiddenOrHasHiddenAncestor, phase)
    XCTAssertGreaterThan(container.visibleRect.width, 100, phase)
    XCTAssertGreaterThan(container.visibleRect.height, 100, phase)
    XCTAssertEqual(child.frame.width, container.bounds.width, accuracy: 1, phase)
    XCTAssertEqual(child.frame.height, container.bounds.height, accuracy: 1, phase)
    XCTAssertTrue(editor.isDescendant(of: child), phase)
    XCTAssertNotNil(editor.window, phase)
    XCTAssertFalse(editor.isHiddenOrHasHiddenAncestor, phase)
    XCTAssertGreaterThan(editor.visibleRect.width, 100, phase)
    XCTAssertGreaterThan(editor.visibleRect.height, 100, phase)
    XCTAssertGreaterThan(child.bounds.height - editor.frame.height, 20, "\(phase): tab chrome needs space")
  }

  private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
  }
}

@MainActor
@Observable
private final class VisibilityFixture {
  let controllers: [BonsplitController]
  let changes: [TabID]
  let terminals: [TabID]
  let editors: [TabID: NSTextView]
  let sidebarController = AppShellRightSidebarSplitController()
  var selected = 0
  var sidebarPresented = true

  init() throws {
    var configuration = BonsplitWorkspaceTabSurface.makeConfiguration()
    configuration.allowCloseTabs = true
    controllers = (0..<2).map { _ in BonsplitController(configuration: configuration) }
    var changes: [TabID] = []
    var terminals: [TabID] = []
    var editors: [TabID: NSTextView] = [:]
    for (index, controller) in controllers.enumerated() {
      let initialTabs = controller.allTabIds
      let changesID = try XCTUnwrap(controller.createTab(title: "Changes \(index)", kind: "changes"))
      let terminalID = try XCTUnwrap(controller.createTab(title: "Terminal \(index)", kind: "terminal"))
      for id in initialTabs { XCTAssertTrue(controller.closeTab(id)) }
      controller.selectTab(terminalID)
      controller.isInteractive = index == 0
      changes.append(changesID)
      terminals.append(terminalID)
      for id in [changesID, terminalID] {
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        editor.string = id == terminalID ? "Terminal \(index)" : "Changes \(index)"
        editors[id] = editor
      }
    }
    self.changes = changes
    self.terminals = terminals
    self.editors = editors
  }

  func select(_ index: Int) {
    controllers[selected].isInteractive = false
    selected = index
    controllers[selected].isInteractive = true
  }
}

private struct VisibilityShell: View {
  let model: VisibilityFixture

  var body: some View {
    AppShellRightSidebarSplitView(
      minimumSidebarWidth: 150, idealSidebarWidth: 240, maximumSidebarWidth: 350,
      controller: model.sidebarController, isSidebarPresented: model.sidebarPresented
    ) {
      BonsplitView(controller: model.controllers[model.selected]) { tab, _ in
        if let editor = model.editors[tab.id] {
          VisibilityEditor(editor: editor)
        }
      } emptyPane: { _ in
        Color.clear
      }
    } sidebar: {
      Text("Git sidebar").frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

@MainActor
@Observable
private final class MacSwitchFixture {
  var selected = 0
  let graphIDs = [UUID(), UUID()]
  @ObservationIgnored private(set) var built: [PaneContentID] = []
  @ObservationIgnored private(set) lazy var surfaces = (0..<2).map { index in
    let paneID = PaneContentID("pane-\(index)")
    return BonsplitWorkspaceTabSurface(
      workspaceTabID: WorkspaceTabID("tab-\(index)"),
      layoutState: .initial(slotID: "slot", paneContentID: paneID, now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(id: paneID, displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal")
      ],
      applySnapshot: { _ in .applied("tab") },
      paneContentRenderer: PaneContentRenderer(render: { [weak self] request in
        AnyView(BuiltPane { self?.built.append(request.paneContentID) })
      }))
  }
}

private struct MacSwitchShell: View {
  let model: MacSwitchFixture

  var body: some View {
    AppShellView(
      currentActionContext: { ActionContextSnapshot() },
      currentBonsplitSurface: { model.surfaces[model.selected] },
      workspaceGraphID: model.graphIDs[model.selected])
  }
}

private struct BuiltPane: NSViewRepresentable {
  let onBuild: () -> Void

  func makeNSView(context: Context) -> NSView {
    onBuild()
    return NSView()
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

private struct VisibilityEditor: NSViewRepresentable {
  let editor: NSTextView
  func makeNSView(context: Context) -> NSTextView { editor }
  func updateNSView(_ nsView: NSTextView, context: Context) {}
}

@MainActor
private final class VisibilityNewTabDelegate: @MainActor BonsplitDelegate {
  var requestedPane: PaneID?

  func splitTabBar(_ controller: BonsplitController, didRequestNewTab kind: String, inPane pane: PaneID) {
    requestedPane = pane
  }
}
