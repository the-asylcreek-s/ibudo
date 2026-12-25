import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowAppearancePlanTests: XCTestCase {
  func testAppManagedTabsGivePaneTabBarsTheTitlebarRow() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(.default, to: window)

    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
    XCTAssertNotEqual(window.toolbar?.identifier, nativeTitlebarToolbarIdentifier)
    XCTAssertEqual(recorder.events, [])
  }

  func testTitlebarTitleVisibilityRefreshOnlyRehidesManagedTitle() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(.default, to: window)
    window.title = "Custom"
    window.titleVisibility = .visible

    controller.refreshTitlebarTitleVisibility(for: window)

    XCTAssertEqual(window.title, "Custom")
    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(recorder.events, [])
  }

  func testDefaultPlanPreservesWindowTitleOrFallsBackToAppTitle() {
    for (title, expected) in [("API", "API"), ("", "ibùdó")] {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false
      )
      window.title = title

      let resolvedTitle = WindowAppearanceController.resolvedWindowTitle(
        for: .default,
        in: window
      )

      XCTAssertEqual(resolvedTitle, expected, "Window title: \(title.debugDescription)")
    }
  }

  func testNativeTitlebarTabChromeUsesCenteredTitleItem() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let titleItemIdentifier = NSToolbarItem.Identifier("com.ibudo.native.titlebar.title")

    controller.apply(nativeTitlebarPlan(), to: window)

    XCTAssertEqual(window.title, "Ibudo")
    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertTrue(window.tabbingMode == .preferred || window.tabbingMode == .automatic)
    XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(
      window.toolbar?.identifier, NSToolbar.Identifier("com.ibudo.native.titlebar.toolbar"))
    XCTAssertEqual(window.toolbarStyle, .unifiedCompact)
    guard let toolbar = window.toolbar else {
      return XCTFail("toolbar should exist")
    }
    let delegate = toolbar.delegate
    let allowed = delegate?.toolbarAllowedItemIdentifiers?(toolbar) ?? []
    let defaultItems = delegate?.toolbarDefaultItemIdentifiers?(toolbar) ?? []

    XCTAssertEqual(
      allowed,
      [.flexibleSpace, titleItemIdentifier, .flexibleSpace]
    )
    XCTAssertEqual(
      defaultItems,
      [.flexibleSpace, titleItemIdentifier, .flexibleSpace]
    )
    XCTAssertEqual(recorder.events, [])
  }

  func testNativeTitlebarDecorationsMatchMainWindowBackground() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let themeFrame = try XCTUnwrap(window.contentView?.superview)
    let titlebarContainer = FakeNSTitlebarContainerView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 40))
    let titlebarBackground = FakeNSTitlebarBackgroundView(frame: titlebarContainer.bounds)
    let titlebarView = FakeNSTitlebarView(frame: titlebarContainer.bounds)
    titlebarContainer.addSubview(titlebarBackground)
    titlebarContainer.addSubview(titlebarView)
    themeFrame.addSubview(titlebarContainer)

    XCTAssertTrue(
      WindowAppearanceController.applyNativeTitlebarDecorations(
        to: window,
        backgroundColor: IbudoTheme.nsBackgroundSurface
      )
    )

    let titlebarBackingColor = try XCTUnwrap(
      NSColor(cgColor: try XCTUnwrap(titlebarContainer.layer?.backgroundColor))?
        .usingColorSpace(.sRGB)
    )
    let expectedBackgroundColor = try XCTUnwrap(IbudoTheme.nsBackground.usingColorSpace(.sRGB))

    XCTAssertNil(titlebarContainer.subviews.first { $0 is NSGlassEffectView })
    XCTAssertEqual(
      titlebarBackingColor.redComponent, expectedBackgroundColor.redComponent, accuracy: 0.0001)
    XCTAssertEqual(
      titlebarBackingColor.greenComponent, expectedBackgroundColor.greenComponent, accuracy: 0.0001)
    XCTAssertEqual(
      titlebarBackingColor.blueComponent, expectedBackgroundColor.blueComponent, accuracy: 0.0001)
    XCTAssertEqual(
      titlebarBackingColor.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertEqual(titlebarView.layer?.backgroundColor, NSColor.clear.cgColor)
    XCTAssertTrue(titlebarBackground.isHidden)
  }

  func testNativeTabTitleLabelsUseIbudoUIFont() {
    let tabBar = FakeNSTabBar(frame: NSRect(x: 0, y: 0, width: 400, height: 32))
    let label = NSTextField(labelWithString: "Ibudo")
    label.font = .systemFont(ofSize: 13)
    tabBar.addSubview(label)

    NativeTitlebarTabChromeCoordinator.applyTabTitleFont(in: tabBar)

    XCTAssertEqual(label.font?.fontName, IbudoTheme.uiFont(size: 13, weight: .medium).fontName)
    XCTAssertEqual(label.font?.pointSize, 13)
  }

  func testNativeTitlebarTabChromeApplyIsIdempotent() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(nativeTitlebarPlan(), to: window)
    let toolbar = try XCTUnwrap(window.toolbar)
    let firstDelegate = toolbar.delegate

    controller.apply(nativeTitlebarPlan(), to: window)

    XCTAssertTrue(toolbar.delegate === firstDelegate)
    XCTAssertEqual(window.toolbar, toolbar)
    XCTAssertEqual(
      window.toolbar?.identifier, NSToolbar.Identifier("com.ibudo.native.titlebar.toolbar"))
    XCTAssertEqual(recorder.events, [])
  }

  func testNativeTitlebarTitleItemCollapsesWhenTabBarExists() {
    let model = TitlebarTitleItemModel(title: "Ibudo", hasTabBar: false)
    let host = NSHostingView(rootView: TitlebarTitleItem(model: model))

    XCTAssertGreaterThan(host.fittingSize.width, 2)

    model.hasTabBar = true
    host.layoutSubtreeIfNeeded()

    XCTAssertLessThanOrEqual(host.fittingSize.width, 2)
  }

  func testNativeChromeDetachesToolbarDelegateWhenWindowCloses() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false

    controller.apply(nativeTitlebarPlan(), to: window)
    let toolbar = try XCTUnwrap(window.toolbar)

    XCTAssertNotNil(toolbar.delegate)

    window.close()

    XCTAssertNil(toolbar.delegate)
  }

  func testCurrentChromeClearsNativeTitlebarCoordinatorState() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let plan = WindowAppearancePlan(
      title: "Ibudo",
      isOpaque: false,
      backgroundColor: .clear,
      prefersLiquidGlass: true,
      titlebarTabChrome: .current
    )
    let nativeToolbarIdentifier = NSToolbar.Identifier("com.ibudo.native.titlebar.toolbar")

    controller.apply(nativeTitlebarPlan(), to: window)
    controller.apply(plan, to: window)

    XCTAssertNil(window.toolbar?.identifier)
    XCTAssertNotEqual(window.toolbar?.identifier, nativeToolbarIdentifier)
    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(recorder.events, [.warning("window_appearance_tab_chrome_fallback")])
  }

  func testNativeTabPlusActionRequestsAppTabCreation() {
    var createRequestCount = 0
    let controller = WindowAppearanceController(
      recorder: InMemoryLifecycleRecorder(),
      onNativeTabCreateRequested: {
        createRequestCount += 1
      }
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(nativeTitlebarPlan(), to: window)
    XCTAssertTrue(window.tryToPerform(#selector(NSResponder.newWindowForTab(_:)), with: nil))

    XCTAssertEqual(createRequestCount, 1)
  }

  func testWindowResolutionDefersCallbackPastCurrentViewUpdate() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let view = WindowResolvingView(frame: .zero)
    let resolvedExpectation = expectation(description: "window resolves")
    var resolvedWindows: [NSWindow] = []
    view.onResolve = {
      resolvedWindows.append($0)
      resolvedExpectation.fulfill()
    }
    window.contentView?.addSubview(view)

    view.resolveWindow()

    XCTAssertTrue(resolvedWindows.isEmpty)
    wait(for: [resolvedExpectation], timeout: 1)
    let resolvedWindow = try XCTUnwrap(resolvedWindows.first)
    XCTAssertTrue(resolvedWindow === window)
  }

  func testWindowResolutionSuppressesRepeatedCallbacksForSameWindow() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let view = WindowResolvingView(frame: .zero)
    let resolvedExpectation = expectation(description: "window resolves once")
    view.onResolve = { _ in
      resolvedExpectation.fulfill()
    }
    window.contentView?.addSubview(view)

    view.resolveWindow()
    wait(for: [resolvedExpectation], timeout: 1)

    let duplicateExpectation = expectation(description: "same window does not resolve again")
    duplicateExpectation.isInverted = true
    view.onResolve = { _ in
      duplicateExpectation.fulfill()
    }

    view.resolveWindow()

    wait(for: [duplicateExpectation], timeout: 0.1)
  }

  func testPrepareAppManagedTitlebarConfiguresWindowSynchronously() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    WindowAppearanceController.prepareAppManagedTitlebar(for: window)

    XCTAssertFalse(window.isOpaque)
    XCTAssertEqual(window.backgroundColor, .clear)
    XCTAssertTrue(window.titlebarAppearsTransparent)
    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(window.titlebarSeparatorStyle, .none)
    XCTAssertEqual(window.tabbingMode, .disallowed)
    XCTAssertLessThan(window.contentView?.additionalSafeAreaInsets.top ?? 0, 0)
    XCTAssertEqual(window.contentView?.safeAreaInsets.top ?? -1, 0, accuracy: 0.5)
  }

  func testWindowAccessorOnAttachRunsSynchronouslyOncePerWindow() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let view = WindowResolvingView(frame: .zero)
    var attachCount = 0
    var attachedWindow: NSWindow?
    view.onAttach = {
      attachCount += 1
      attachedWindow = $0
    }

    window.contentView?.addSubview(view)
    view.resolveWindow()

    XCTAssertEqual(attachCount, 1)
    XCTAssertTrue(attachedWindow === window)
  }

  func testWindowAccessorTrailingClosureBindsToDeferredOnResolve() async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    var resolvedWindow: NSWindow?
    let accessor = WindowAccessor { resolvedWindow = $0 }
    XCTAssertNil(accessor.onAttach)

    let host = NSHostingView(rootView: Color.clear.background(accessor))
    window.contentView = host
    host.layoutSubtreeIfNeeded()

    // Unlabelled trailing closure must bind to deferred onResolve, not synchronous onAttach.
    XCTAssertNil(resolvedWindow)
    for _ in 0..<10 where resolvedWindow == nil {
      await Task.yield()
    }
    XCTAssertTrue(resolvedWindow === window)
  }

  func testOutdatedToastPanelFollowsTheRegionItOverlaysAndDetachesOnViewRemoval() {
    func region(sidebar: CGFloat, below: CGFloat) -> some View {
      LocalServerOutdatedToastOverlay(notice: .available, restart: {}, dismiss: {})
        .padding(.trailing, sidebar)
        .padding(.bottom, below)
    }

    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 120, width: 900, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: region(sidebar: 0, below: 0))
    window.contentView = host
    host.layoutSubtreeIfNeeded()

    let childPanel = window.childWindows?.first
    XCTAssertNotNil(childPanel)
    XCTAssertEqual(childPanel?.canBecomeKey, false)
    XCTAssertEqual(childPanel?.canBecomeMain, false)
    XCTAssertEqual(childPanel?.frame.maxX ?? -1, window.frame.maxX, accuracy: 0.5)
    XCTAssertEqual(childPanel?.frame.minY ?? -1, window.frame.minY, accuracy: 0.5)

    // An opening sidebar and composer shrink the region; the panel stays in its corner.
    host.rootView = region(sidebar: 300, below: 80)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(childPanel?.frame.maxX ?? -1, window.frame.maxX - 300, accuracy: 0.5)
    XCTAssertEqual(childPanel?.frame.minY ?? -1, window.frame.minY + 80, accuracy: 0.5)

    window.setFrame(NSRect(x: 60, y: 90, width: 1000, height: 700), display: false)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(childPanel?.frame.maxX ?? -1, window.frame.maxX - 300, accuracy: 0.5)
    XCTAssertEqual(childPanel?.frame.minY ?? -1, window.frame.minY + 80, accuracy: 0.5)

    // A region narrower than the card keeps the panel inside it.
    host.rootView = region(sidebar: 700, below: 0)
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(childPanel?.frame.minX ?? -1, window.frame.minX, accuracy: 0.5)
    XCTAssertEqual(childPanel?.frame.maxX ?? -1, window.frame.maxX - 700, accuracy: 0.5)

    // Removing the host view tears down the child panel immediately.
    window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
    XCTAssertTrue(window.childWindows?.isEmpty ?? true)
  }

}

@MainActor
private func nativeTitlebarPlan() -> WindowAppearancePlan {
  WindowAppearancePlan(
    title: "Ibudo",
    isOpaque: false,
    backgroundColor: .clear,
    prefersLiquidGlass: true,
    titlebarTabChrome: .native
  )
}

private final class FakeNSTitlebarContainerView: NSView {}

private final class FakeNSTitlebarBackgroundView: NSView {}

private final class FakeNSTitlebarView: NSView {}

private final class FakeNSTabBar: NSView {}
