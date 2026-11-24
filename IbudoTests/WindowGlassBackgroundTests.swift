import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowGlassBackgroundTests: XCTestCase {
  func testGlassBackgroundUsesThemeTintAndRegularStyle() throws {
    let view = WindowGlassBackgroundRootView()
    let tintColor = try XCTUnwrap(view.glassEffectView.tintColor?.usingColorSpace(.sRGB))
    let backgroundColor = try XCTUnwrap(IbudoTheme.nsBackground.usingColorSpace(.sRGB))

    XCTAssertEqual(view.glassEffectView.style, .regular)
    XCTAssertEqual(tintColor.redComponent, backgroundColor.redComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.greenComponent, backgroundColor.greenComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.blueComponent, backgroundColor.blueComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertEqual(view.layer?.backgroundColor, NSColor.clear.cgColor)
    XCTAssertEqual(view.glassEffectView.cornerRadius, 0)
  }

  func testGlassBackgroundCanUseClearStyle() {
    let view = WindowGlassBackgroundRootView()

    view.updateTheme(glassStyle: .clear)

    XCTAssertEqual(view.glassEffectView.style, .clear)
  }

  func testGlassBackgroundCanBeHidden() {
    let view = WindowGlassBackgroundRootView()

    view.updateTheme(glassStyle: .off)

    XCTAssertTrue(view.glassEffectView.isHidden)
  }

  func testGlassBackgroundExtendsUnderTitlebarSafeArea() {
    let view = WindowGlassBackgroundRootView()
    let themeFrame = FakeThemeFrameView(frame: .zero)

    view.updateTitlebarInset(from: themeFrame)

    XCTAssertEqual(view.glassTopOffset, -28)
  }

  func testAppManagedTabsRefreshUpdatesHostedRootFromModelProviders() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let modelProviderState = TitlebarNavigationModelProviderState()
    modelProviderState.stripModel = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Base", isSelected: true)
      ],
      selectedTabID: "tab-1"
    )

    controller.apply(
      .default,
      to: window,
      workspaceSwitcherModel: { modelProviderState.switcherModel },
      workspaceTabStripModel: { modelProviderState.stripModel }
    )

    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
    let hostingView = try XCTUnwrap(
      accessory.view as? NSHostingView<TitlebarWorkspaceNavigationView>
    )
    XCTAssertEqual(hostingView.rootView.workspaceTabStripModel.selectedTabID, "tab-1")
    let originalWidth = accessory.preferredContentSize.width

    modelProviderState.switcherModel = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        ),
        .init(
          id: "workspace-1",
          name: String(repeating: "Long workspace name ", count: 12),
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "workspace-1"
    )
    modelProviderState.stripModel = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-2", index: 1, title: "Feature", isSelected: true)
      ],
      selectedTabID: "tab-2"
    )

    controller.refreshAppManagedTitlebarAccessory(for: window)

    XCTAssertEqual(hostingView.rootView.workspaceSwitcherModel.selectedWorkspaceID, "workspace-1")
    XCTAssertEqual(hostingView.rootView.workspaceTabStripModel.selectedTabID, "tab-2")
    XCTAssertEqual(accessory.preferredContentSize.width, originalWidth)
    XCTAssertEqual(
      accessory.preferredContentSize.width,
      AppChromeStyle.workspaceSwitcherMaximumWidth
        + AppChromeStyle.workspaceTabMinimumWidth
        + AppChromeStyle.workspaceTabAddButtonWidth
    )
    XCTAssertEqual(recorder.events, [])
  }
}

private final class FakeThemeFrameView: NSView {
  override var safeAreaInsets: NSEdgeInsets {
    NSEdgeInsets(top: 28, left: 0, bottom: 0, right: 0)
  }
}

@MainActor
private final class TitlebarNavigationModelProviderState {
  var switcherModel = WorkspaceSwitcherModel.placeholder
  var stripModel = WorkspaceTabStripModel.placeholder
}
