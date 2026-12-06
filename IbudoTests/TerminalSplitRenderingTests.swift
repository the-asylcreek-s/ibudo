import AppKit
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import IOSurface
import SwiftUI
import XCTest

@testable import GhosttyTerminal

@MainActor
final class TerminalSplitRenderingTests: XCTestCase {
  func testSurvivingTerminalsStayAttachedAfterDropAndRemoval() throws {
    _ = NSApplication.shared
    let store = WorkspaceStore(defaultTerminalCWD: "/").selectedTabStore
    let adapter = InMemorySplitTerminalAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(registry: registry, defaultTerminalCWD: "/")
    bootstrap.prepareExistingTerminals(in: store)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store, paneContentRenderer: bootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: bootstrap)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let top = try XCTUnwrap(store.selectedTab?.paneContents.first?.id)
    let topSlot = try XCTUnwrap(store.selectedTab?.layoutState.slotRecords.first?.id)
    XCTAssertEqual(surface.performSplitDown(targetPaneContentID: top), .succeeded)
    let bottomLeft = try XCTUnwrap(store.selectedTab?.paneContents.last?.id)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: bottomLeft), .succeeded)
    let bottomRight = try XCTUnwrap(store.selectedTab?.paneContents.last?.id)

    let bounds = NSRect(x: 0, y: 0, width: 960, height: 680)
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: BonsplitPaneLayoutView(surface: surface))
    window.contentView = host
    defer {
      window.close()
      adapter.releaseSurfaces()
    }
    window.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))

    let topView = try XCTUnwrap(adapter.views[top])
    let leftView = try XCTUnwrap(adapter.views[bottomLeft])
    let rightView = try XCTUnwrap(adapter.views[bottomRight])
    let topSurface = try XCTUnwrap(topView.surface)
    let leftSurface = try XCTUnwrap(leftView.surface)
    try assertRendered([topView, leftView, rightView], in: host, phase: "initial")

    XCTAssertEqual(
      surface.performSplitWithPane(paneContentID: bottomLeft, targetSlotID: topSlot, edge: .right),
      .succeeded)
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    try assertRendered([topView, leftView, rightView], in: host, phase: "drop")
    XCTAssertIdentical(topView.surface, topSurface)
    XCTAssertIdentical(leftView.surface, leftSurface)

    // The server's rows remove the pane from the store; the surface follows the store.
    guard case .closed = store.closePaneContent(bottomRight, in: store.selectedTabID) else {
      return XCTFail("Could not remove the pane")
    }
    guard case .applied = surface.reconcile() else { return XCTFail("Surface did not reconcile") }
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    try assertRendered([topView, leftView], in: host, phase: "close")
    XCTAssertNil(rightView.window)
    XCTAssertIdentical(topView.surface, topSurface)
    XCTAssertIdentical(leftView.surface, leftSurface)
  }

  private func assertRendered(_ views: [AppTerminalView], in host: NSView, phase: String) throws {
    for view in views {
      XCTAssertTrue(view.isDescendant(of: host), phase)
      XCTAssertFalse(view.isHiddenOrHasHiddenAncestor, phase)
      XCTAssertGreaterThan(view.visibleRect.width, 0, phase)
      XCTAssertGreaterThan(view.visibleRect.height, 0, phase)
      let layer = try XCTUnwrap(view.layer, phase)
      let frame = try XCTUnwrap(layer.contents as? IOSurface, phase)
      XCTAssertEqual(frame.width, Int(view.bounds.width * layer.contentsScale), phase)
      XCTAssertEqual(frame.height, Int(view.bounds.height * layer.contentsScale), phase)
    }
  }
}

@MainActor
private final class InMemorySplitTerminalAdapter: TerminalRuntimeAdapter,
  TerminalRenderingVisibilityAdapter
{
  private let controller = TerminalController()
  private(set) var views: [PaneContentID: AppTerminalView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    let view = AppTerminalView(frame: .zero)
    let session = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
    view.configuration = .init(backend: .inMemory(session))
    view.controller = controller
    session.receive("Terminal \(request.paneContentID.rawValue)")
    views[request.paneContentID] = view
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView { views[paneContentID] ?? NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }

  func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID) {
    views[paneContentID]?.setSurfaceVisible(visible)
  }

  func releaseSurfaces() {
    for view in views.values { view.releaseSurface() }
  }
}
