import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellRightSidebarSplitViewTests: XCTestCase {
  func testImperativeCollapseAndRestoreRetainsHostsAndRestoresPreviousWidth() throws {
    let container = AppShellRightSidebarSplitView<Color, Text>.SplitContainerView(
      leading: .clear, sidebar: Text("Original"))
    let coordinator = AppShellRightSidebarSplitView<Color, Text>.Coordinator(
      controller: AppShellRightSidebarSplitController())
    coordinator.container = container
    container.splitView.delegate = coordinator
    defer { withExtendedLifetime(coordinator) {} }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = container
    container.configure(
      leading: .clear, sidebar: Text("Original"),
      minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300)
    container.layoutSubtreeIfNeeded()
    let leadingHost = try XCTUnwrap(container.splitView.arrangedSubviews.first)
    weak var sidebarHost = container.sidebarHost
    container.splitView.setPosition(549, ofDividerAt: 0)
    container.layoutSubtreeIfNeeded()
    let userWidth = try XCTUnwrap(sidebarHost).frame.width
    XCTAssertNotEqual(userWidth, 200, accuracy: 1)

    XCTAssertTrue(container.collapseSidebar())
    XCTAssertFalse(container.collapseSidebar())
    XCTAssertNotNil(sidebarHost)
    XCTAssertFalse(try XCTUnwrap(sidebarHost).isDescendant(of: container.splitView))
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 1)
    window.setContentSize(NSSize(width: 1000, height: 500))
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(leadingHost.frame.width, container.splitView.bounds.width, accuracy: 0.5)

    container.configure(
      leading: .clear, sidebar: Text("Updated while closed"),
      minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300,
      isSidebarPresented: false)
    XCTAssertEqual(sidebarHost?.rootView, Text("Updated while closed"))
    XCTAssertTrue(container.restoreSidebar())
    XCTAssertFalse(container.restoreSidebar())
    container.layoutSubtreeIfNeeded()
    XCTAssertTrue(container.splitView.arrangedSubviews.first === leadingHost)
    XCTAssertTrue(try XCTUnwrap(sidebarHost).isDescendant(of: container.splitView))
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 2)
    XCTAssertEqual(try XCTUnwrap(sidebarHost).frame.width, userWidth, accuracy: 1)
    XCTAssertEqual(container.splitView.holdingPriorityForSubview(at: 1), .defaultHigh)
  }

  func testInitiallyClosedAtZeroSizeCanRestoreAfterLayout() throws {
    let container = AppShellRightSidebarSplitView<Color, Color>.SplitContainerView(
      leading: .clear, sidebar: .clear)
    let coordinator = AppShellRightSidebarSplitView<Color, Color>.Coordinator(
      controller: AppShellRightSidebarSplitController())
    coordinator.container = container
    container.splitView.delegate = coordinator
    defer { withExtendedLifetime(coordinator) {} }
    container.configure(
      leading: .clear, sidebar: .clear,
      minimumSidebarWidth: 150, idealSidebarWidth: 200, maximumSidebarWidth: 300,
      isSidebarPresented: false)
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 1)
    XCTAssertTrue(container.isImmediatelyCollapsed)
    container.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(container.splitView.arrangedSubviews.first?.frame.width, 800)
    XCTAssertTrue(container.restoreSidebar())
    container.layoutSubtreeIfNeeded()
    XCTAssertEqual(container.splitView.arrangedSubviews.count, 2)
    XCTAssertEqual(try XCTUnwrap(container.splitView.arrangedSubviews.last).frame.width, 200, accuracy: 1)
  }

  func testChangedSettingReplacesDraggedWidthOfOpenSidebar() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 500)
    XCTAssertEqual(sidebar.width, 500, accuracy: 1)

    sidebar.drag(to: 350)
    sidebar.configure(ideal: 500)
    XCTAssertEqual(sidebar.width, 350, accuracy: 1)

    sidebar.configure(ideal: 450)
    XCTAssertEqual(sidebar.width, 450, accuracy: 1)
  }

  func testDraggedWidthSurvivesHideUntilTheSettingChanges() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 500)
    sidebar.drag(to: 350)

    sidebar.configure(ideal: 500, isPresented: false)
    sidebar.configure(ideal: 500)
    XCTAssertEqual(sidebar.width, 350, accuracy: 1)

    sidebar.configure(ideal: 500, isPresented: false)
    sidebar.configure(ideal: 450, isPresented: false)
    sidebar.configure(ideal: 450)
    XCTAssertEqual(sidebar.width, 450, accuracy: 1)
  }

  func testSettingChangedWhileHidingOpensAtNewWidth() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 500)
    sidebar.drag(to: 350)

    sidebar.configure(ideal: 450, isPresented: false)
    sidebar.configure(ideal: 450)
    XCTAssertEqual(sidebar.width, 450, accuracy: 1)
  }

  func testANarrowWindowLimitsTheSidebarOnlyWhileItIsNarrow() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 580)
    sidebar.resizeWindow(to: 700)
    XCTAssertEqual(sidebar.width, 420, accuracy: 1)
    sidebar.resizeWindow(to: 1000)
    XCTAssertEqual(sidebar.width, 580, accuracy: 1)

    sidebar.drag(to: 500)
    sidebar.resizeWindow(to: 450)
    XCTAssertEqual(sidebar.width, 320, accuracy: 1)
    sidebar.configure(ideal: 580, isPresented: false)
    sidebar.configure(ideal: 580)
    XCTAssertEqual(sidebar.width, 320, accuracy: 1)
    sidebar.resizeWindow(to: 1000)
    XCTAssertEqual(sidebar.width, 500, accuracy: 1)
  }

  func testTheWidthReturnsWhenTheNewMaximumArrivesBeforeTheNewFrame() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 580)
    sidebar.resizeWindow(to: 500)
    sidebar.resizeWindow(to: 1000, maximumFirst: true)
    XCTAssertEqual(sidebar.width, 580, accuracy: 1)
  }

  func testConfiguredWidthIsClampedToTheWindowMaximum() {
    let sidebar = SidebarFixture()
    sidebar.configure(ideal: 1200)
    XCTAssertEqual(sidebar.width, 600, accuracy: 1)
  }
}

@MainActor
final class SidebarKeyboardTests: XCTestCase {
  private struct Terminal: NSViewRepresentable {
    final class Surface: NSView {
      override var acceptsFirstResponder: Bool { true }
    }
    let surface: Surface
    func makeNSView(context: Context) -> Surface { surface }
    func updateNSView(_ nsView: Surface, context: Context) {}
  }

  private struct Panel: View {
    let target: Target
    enum Target { case none, field, list }

    var body: some View {
      VStack {
        TextField("Message", text: .constant("")).sidebarKeyboardTarget(target == .field)
        if target == .list {
          ScrollView { Text("Row") }.focusable().sidebarKeyboardTarget()
        }
      }
    }
  }

  private typealias Split = AppShellRightSidebarSplitView<Terminal, AnyView>

  private let surface = Terminal.Surface()
  private var window: NSWindow!
  private var split: Split.SplitContainerView!

  override func setUp() async throws {
    split = Split.SplitContainerView(
      leading: Terminal(surface: surface), sidebar: AnyView(EmptyView()))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = split
  }

  override func tearDown() async throws {
    window.close()
  }

  private func show(_ target: Panel.Target, takesKeyboard: Bool) {
    split.configure(
      leading: Terminal(surface: surface),
      sidebar: AnyView(Panel(target: target).environment(\.sidebarTakesKeyboard, takesKeyboard)),
      minimumSidebarWidth: 250, idealSidebarWidth: 300, maximumSidebarWidth: 400)
    split.layoutSubtreeIfNeeded()
  }

  private func waitForSidebarKeyboard() {
    let deadline = Date().addingTimeInterval(2)
    while !split.sidebarContentOwnsKeyboardFocus, Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    XCTAssertTrue(split.sidebarContentOwnsKeyboardFocus)
  }

  func testPanelKeysRunOnlyWhileTheSidebarHasTheKeyboard() throws {
    let pane = PaneActionContext(id: "pane", index: 1, kind: .terminal, title: "Terminal")
    let base = ActionContextSnapshot(
      keyboardOwnerPane: pane, selectedPane: pane, activePanelMode: .git)
    let coordinator = FocusTransitionCoordinator()
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: .defaults, registry: try ActionRegistry.builtIns()).map)
    func commits() throws -> Bool {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
          windowNumber: window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      let context = coordinator.routeContext(
        for: event, actionContext: base, firstResponder: window.firstResponder,
        focusedWindowID: "\(window.windowNumber)", windowHasModalSurface: false)
      let decision = router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-return"), isTextInput: false), context: context)
      guard case .dispatch(let request, _) = decision else { return false }
      return request.id == "git.commit"
    }

    for target in [Panel.Target.field, .list] {
      show(target, takesKeyboard: false)
      window.makeFirstResponder(surface)
      XCTAssertFalse(try commits(), "the terminal has the keyboard")

      show(target, takesKeyboard: true)
      waitForSidebarKeyboard()
      XCTAssertTrue(try commits(), "\(target)")
      show(target, takesKeyboard: false)
    }

    // The palette gives the keyboard back to the list it was opened from.
    let list = window.firstResponder
    let captured = coordinator.captureCurrentFocus(
      window: window, actionContext: base, reason: .commandPaletteOpened)
    window.makeFirstResponder(surface)
    coordinator.restore(captured, reason: .commandPaletteClosed)
    XCTAssertTrue(window.firstResponder === list)
  }

  func testAPanelThatAppearsAfterTheRequestTakesTheKeyboard() {
    show(.none, takesKeyboard: true)
    window.makeFirstResponder(surface)

    show(.list, takesKeyboard: true)

    waitForSidebarKeyboard()
  }
}

/// A laid-out split view in a 1000 point window whose sidebar may take 320 points to 60% of it.
@MainActor
private final class SidebarFixture {
  private let container = AppShellRightSidebarSplitView<Color, Color>.SplitContainerView(
    leading: .clear, sidebar: .clear)
  private let coordinator = AppShellRightSidebarSplitView<Color, Color>.Coordinator(
    controller: AppShellRightSidebarSplitController())

  init() {
    coordinator.container = container
    container.splitView.delegate = coordinator
    container.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
  }

  var width: CGFloat { container.sidebarHost.frame.width }

  func configure(ideal: CGFloat, isPresented: Bool = true) {
    configureWithoutLayout(
      ideal: ideal, isPresented: isPresented, windowWidth: container.frame.width)
    container.layoutSubtreeIfNeeded()
  }

  private func configureWithoutLayout(ideal: CGFloat, isPresented: Bool, windowWidth: CGFloat) {
    container.configure(
      leading: .clear, sidebar: .clear,
      minimumSidebarWidth: 320, idealSidebarWidth: ideal,
      maximumSidebarWidth: max(320, windowWidth * 0.6),
      isSidebarPresented: isPresented)
  }

  func resizeWindow(to width: CGFloat, maximumFirst: Bool = false) {
    if maximumFirst {
      configureWithoutLayout(
        ideal: container.idealSidebarWidth, isPresented: true, windowWidth: width)
    }
    container.frame.size.width = width
    container.layoutSubtreeIfNeeded()
    configure(ideal: container.idealSidebarWidth)
  }

  func drag(to width: CGFloat) {
    let splitView = container.splitView
    splitView.setPosition(
      splitView.bounds.width - splitView.dividerThickness - width, ofDividerAt: 0)
    container.layoutSubtreeIfNeeded()
  }
}
