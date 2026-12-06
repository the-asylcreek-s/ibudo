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
  func testSurvivingTerminalsStayAttachedAfterRemoval() throws {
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
    guard case .created(let bottomLeft) = store.createLocalTerminalPane(),
      case .created(let bottomRight) = store.createLocalTerminalPane()
    else {
      return XCTFail("Could not create split terminals")
    }
    let now = Date(timeIntervalSince1970: 1)
    let layout = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1", axis: .vertical, ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .split(
            SerializedSplitLayoutBranch(
              id: "split-2", axis: .horizontal, ratio: 0.5,
              first: .leaf(slotID: "slot-2"), second: .leaf(slotID: "slot-3"))))),
      selectedSlotID: "slot-3",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1", contentIDs: [top], selectedContentID: top, createdAt: now, updatedAt: now),
        PaneSlotRecord(
          id: "slot-2", contentIDs: [bottomLeft], selectedContentID: bottomLeft,
          createdAt: now, updatedAt: now),
        PaneSlotRecord(
          id: "slot-3", contentIDs: [bottomRight], selectedContentID: bottomRight,
          createdAt: now, updatedAt: now),
      ])
    XCTAssertEqual(store.applyBonsplitLayoutSnapshot(layout), .applied(store.selectedTabID))
    bootstrap.prepareExistingTerminals(in: store)
    surface.installRestoredTab(try XCTUnwrap(store.selectedTab))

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

    // The server's rows remove the pane from the store; the surface follows the store.
    guard case .closed = store.closePaneContent(bottomRight, in: store.selectedTabID) else {
      return XCTFail("Could not remove the pane")
    }
    surface.installRestoredTab(try XCTUnwrap(store.selectedTab))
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
