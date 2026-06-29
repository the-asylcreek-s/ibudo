import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowAppearancePlanTests: XCTestCase {
  func testDefaultPlanIsLiquidGlassReady() {
    let plan = WindowAppearancePlan.default

    XCTAssertEqual(plan.title, "Ibudo")
    XCTAssertFalse(plan.isOpaque)
    XCTAssertTrue(plan.prefersLiquidGlass)
    XCTAssertEqual(plan.backgroundColor, NSColor.clear)
    XCTAssertEqual(plan.titlebarTabChrome, .appManagedTabs)
  }

  func testAppManagedTabsUseTitlebarAccessoryWithoutFallbackWarning() {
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
    XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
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
    let accessoryCount = window.titlebarAccessoryViewControllers.count
    window.title = "Custom"
    window.titleVisibility = .visible

    controller.refreshTitlebarTitleVisibility(for: window)

    XCTAssertEqual(window.title, "Custom")
    XCTAssertEqual(window.titleVisibility, .hidden)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, accessoryCount)
    XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(recorder.events, [])
  }

  func testAppManagedTabsInstallLeftTitlebarAccessoryWithVisibleWidth() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(.default, to: window)

    XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.first?.layoutAttribute, .left)
    XCTAssertEqual(
      window.titlebarAccessoryViewControllers.first?.view.frame.width,
      AppChromeStyle.workspaceSwitcherButtonWidth(model: .placeholder) + 152
    )
    XCTAssertEqual(
      window.titlebarAccessoryViewControllers.first?.preferredContentSize.width,
      AppChromeStyle.workspaceSwitcherButtonWidth(model: .placeholder) + 152
    )
    XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(recorder.events, [])
  }

  func testAppManagedTabsAccessoryWidthFitsFullTabTitle() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let title = "Production Cluster Observability"
    let tabs = [
      WorkspaceTabStripItem(
        id: "tab-1",
        index: 1,
        title: title,
        isSelected: true
      ),
      WorkspaceTabStripItem(
        id: "tab-2",
        index: 2,
        title: "API",
        isSelected: false
      ),
    ]
    let titleWidth = (title as NSString).size(
      withAttributes: [
        .font: IbudoTheme.uiFont(
          size: AppChromeStyle.workspaceTabTitleFontSize,
          weight: .medium
        )
      ]
    ).width
    let expectedTabWidth = max(
      AppChromeStyle.workspaceTabMinimumWidth,
      ceil(titleWidth + 52)
    )
    let expectedAccessoryWidth =
      AppChromeStyle.workspaceSwitcherButtonWidth(model: .placeholder)
      + expectedTabWidth
      + AppChromeStyle.workspaceTabMinimumWidth
      + AppChromeStyle.workspaceTabAddButtonWidth

    controller.apply(
      .default,
      to: window,
      workspaceTabStripModel: {
        WorkspaceTabStripModel(tabs: tabs, selectedTabID: "tab-1")
      }
    )

    XCTAssertGreaterThan(expectedAccessoryWidth, 252)
    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)

    XCTAssertEqual(
      accessory.view.frame.width,
      expectedAccessoryWidth,
      accuracy: 0.5
    )
    XCTAssertEqual(
      accessory.preferredContentSize.width,
      expectedAccessoryWidth,
      accuracy: 0.5
    )
    XCTAssertEqual(recorder.events, [])
  }

  func testAppManagedTabsAccessoryWidthCapsAtNinetyFivePercentOfWindowWidth() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let tabs = (1...20).map { index in
      WorkspaceTabStripItem(
        id: WorkspaceTabID("tab-\(index)"),
        index: index,
        title: "Tab \(index)",
        isSelected: index == 1
      )
    }

    controller.apply(
      .default,
      to: window,
      workspaceTabStripModel: {
        WorkspaceTabStripModel(tabs: tabs, selectedTabID: "tab-1")
      }
    )

    XCTAssertEqual(window.titlebarAccessoryViewControllers.first?.view.frame.width, 760)
    XCTAssertEqual(window.titlebarAccessoryViewControllers.first?.preferredContentSize.width, 760)
    XCTAssertEqual(recorder.events, [])
  }

  func testAppManagedTabsAccessoryHostsWorkspaceNavigationRoot() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    controller.apply(.default, to: window)

    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
    let hostingView = try XCTUnwrap(
      accessory.view as? NSHostingView<TitlebarWorkspaceNavigationView>
    )

    XCTAssertEqual(hostingView.rootView.workspaceSwitcherModel, .placeholder)
    XCTAssertEqual(hostingView.rootView.workspaceTabStripModel, .placeholder)
    XCTAssertEqual(recorder.events, [])
  }

  func testWorkspaceSwitcherWidthMatchesRenderedTotalWidth() {
    let host = NSHostingView(
      rootView: WorkspaceSwitcherView(
        model: .placeholder,
        dispatchAction: { _, _ in
          .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
        }
      )
    )

    XCTAssertLessThanOrEqual(
      host.fittingSize.width,
      AppChromeStyle.workspaceSwitcherButtonWidth(model: .placeholder) + 0.5
    )
  }

  func testAppManagedTabsRefreshesHostedRootWhenOnlyDispatchClosuresChange() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    var workspaceCalls: [String] = []

    controller.apply(
      .default,
      to: window,
      dispatchWorkspaceAction: { request, _ in
        workspaceCalls.append("first:\(request.id.rawValue)")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    controller.apply(
      .default,
      to: window,
      dispatchWorkspaceAction: { request, _ in
        workspaceCalls.append("second:\(request.id.rawValue)")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
    let hostingView = try XCTUnwrap(
      accessory.view as? NSHostingView<TitlebarWorkspaceNavigationView>
    )
    _ = hostingView.rootView.dispatchWorkspaceAction(
      ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]),
      .none
    )

    XCTAssertEqual(workspaceCalls, ["second:workspace.select"])
  }

  func testClearTitlebarBackgroundResolvesToSharedAppSurface() {
    let resolvedBackground = WindowAppearanceController.resolvedTitlebarBackground(for: .clear)

    XCTAssertEqual(resolvedBackground, IbudoTheme.nsBackgroundSurface)
    XCTAssertEqual(
      resolvedBackground.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
  }

  func testOpaqueTitlebarBackgroundIsNotUsedForClearAppSurface() {
    let resolvedBackground = WindowAppearanceController.resolvedTitlebarBackground(for: .clear)

    XCTAssertNotEqual(resolvedBackground.alphaComponent, IbudoTheme.nsBackground.alphaComponent)
  }

  func testDefaultPlanPreservesExistingWindowTitleForNativeTabLabel() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "API"

    let resolvedTitle = WindowAppearanceController.resolvedWindowTitle(
      for: .default,
      in: window
    )

    XCTAssertEqual(resolvedTitle, "API")
  }

  func testDefaultPlanFallsBackToAppTitleWhenWindowTitleIsEmpty() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )

    let resolvedTitle = WindowAppearanceController.resolvedWindowTitle(
      for: .default,
      in: window
    )

    XCTAssertEqual(resolvedTitle, "Ibudo")
  }

  func testPlanCanDisableNativeTitlebarTabChrome() {
    let plan = WindowAppearancePlan(
      title: "Ibudo",
      isOpaque: false,
      backgroundColor: .clear,
      prefersLiquidGlass: true,
      titlebarTabChrome: .current
    )

    XCTAssertEqual(plan.titlebarTabChrome, .current)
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

  func testNativeChromeDetachesToolbarDelegateWhenTabbedWindowCloses() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let parentWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let childWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    parentWindow.isReleasedWhenClosed = false
    childWindow.isReleasedWhenClosed = false

    controller.apply(nativeTitlebarPlan(), to: parentWindow)
    controller.apply(nativeTitlebarPlan(), to: childWindow)
    parentWindow.addTabbedWindow(childWindow, ordered: .above)

    let childToolbar = try XCTUnwrap(childWindow.toolbar)
    XCTAssertNotNil(childToolbar.delegate)

    childWindow.close()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))

    XCTAssertNil(childToolbar.delegate)

    parentWindow.close()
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

  func testNativeChromeUnavailableFallsBackToCurrentChrome() {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [],
      backing: .buffered,
      defer: false
    )

    controller.apply(nativeTitlebarPlan(), to: window)

    XCTAssertEqual(
      recorder.events,
      [
        .warning("window_appearance_tab_chrome_unavailable"),
        .warning("window_appearance_tab_chrome_fallback"),
      ])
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

  func testAppBundleExportsBonsplitTabDragTypes() throws {
    let declarations = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations")
        as? [[String: Any]]
    )
    let identifiers = Set(declarations.compactMap { $0["UTTypeIdentifier"] as? String })

    XCTAssertTrue(identifiers.contains("com.splittabbar.tabitem"))
    XCTAssertTrue(identifiers.contains("com.splittabbar.tabtransfer"))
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
