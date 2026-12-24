import AppKit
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
