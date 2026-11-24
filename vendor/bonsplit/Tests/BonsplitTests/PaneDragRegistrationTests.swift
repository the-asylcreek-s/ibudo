import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Bonsplit

final class PaneDragRegistrationTests: XCTestCase {
  @MainActor
  func testPaneRegistersOnlyTabTransfersAboveContent() throws {
    let controller = BonsplitController()
    let pane = try XCTUnwrap(controller.internalController.rootNode.allPanes.first)
    let tabType = NSPasteboard.PasteboardType(UTType.tabTransfer.identifier)
    let content = NSView()
    content.registerForDraggedTypes([.string, .fileURL])
    let hostingView = NSHostingView(rootView: PaneContainerView(
      pane: pane,
      bonsplitController: controller,
      contentBuilder: { _, _ in HostedContent(view: content) },
      emptyPaneBuilder: { _ in EmptyView() }
    ))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.borderless], backing: .buffered, defer: true
    )
    window.contentView = hostingView
    hostingView.layoutSubtreeIfNeeded()

    let center = content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.midY), to: nil)
    let destinations = descendants(of: hostingView).filter { view in
      view.bounds.contains(view.convert(center, from: nil)) && !view.registeredDraggedTypes.isEmpty
    }

    XCTAssertTrue(destinations.contains { $0 === content })
    let paneTargets = destinations.filter { $0 !== content }
    XCTAssertEqual(paneTargets.map(\.registeredDraggedTypes), [[tabType]])
    guard let target = paneTargets.first, target.registeredDraggedTypes == [tabType] else { return }
    let parent = try XCTUnwrap(target.superview)
    XCTAssertNil(target.hitTest(parent.convert(center, from: nil)))
    let targetFrame = target.convert(target.bounds, to: nil)
    XCTAssertEqual(targetFrame, content.convert(content.bounds, to: nil))
    XCTAssertNil(controller.internalController.draggingTab)

    let tab = try XCTUnwrap(pane.tabs.first)
    controller.internalController.activeDragTab = tab
    controller.internalController.activeDragSourcePaneId = pane.id
    let drag = TestDrag(location: NSPoint(x: targetFrame.midX, y: targetFrame.maxY - 1))
    defer { drag.draggingPasteboard.releaseGlobally() }
    XCTAssertTrue(drag.draggingPasteboard.setString("dropped text", forType: .string))
    XCTAssertEqual(target.draggingEntered(drag), [])
    XCTAssertEqual(target.draggingUpdated(drag), [])
    XCTAssertFalse(target.performDragOperation(drag))

    drag.draggingPasteboard.clearContents()
    let transfer = TabTransferData(tab: tab, sourcePaneId: pane.id.id)
    XCTAssertTrue(drag.draggingPasteboard.setData(try JSONEncoder().encode(transfer), forType: tabType))
    var request: BonsplitController.LocalTabDropRequest?
    controller.onLocalTabDrop = {
      request = $0
      return true
    }
    XCTAssertEqual(target.draggingEntered(drag), .move)
    target.draggingExited(drag)
    XCTAssertEqual(target.draggingUpdated(drag), .move)
    XCTAssertEqual(target.draggingEntered(drag), .move)
    XCTAssertTrue(target.performDragOperation(drag))
    XCTAssertEqual(request?.tabId, TabID(id: tab.id))
    guard case .split(let targetPane, .up) = request?.destination else {
      return XCTFail("Expected a split above the pane")
    }
    XCTAssertEqual(targetPane, pane.id)
  }

  @MainActor
  private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of: $0) }
  }

  private struct HostedContent: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  @MainActor
  private final class TestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("bonsplit-drop-test-\(UUID().uuidString)"))
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggingDestinationWindow: NSWindow? = nil
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(location: NSPoint) { draggingLocation = location }

    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
      options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
      searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
  }
}
