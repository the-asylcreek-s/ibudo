import AppKit
import SwiftUI
import XCTest
@testable import Bonsplit

@MainActor
final class DividerDragGeometryTests: XCTestCase {
    private final class GeometryDelegate: BonsplitDelegate {
        var snapshots: [LayoutSnapshot] = []

        func splitTabBar(_ controller: BonsplitController, didChangeGeometry snapshot: LayoutSnapshot) {
            snapshots.append(snapshot)
        }
    }

    func testDividerTrackingPublishesFinalGeometryWithoutAnotherResize() throws {
        let controller = BonsplitController()
        let firstPane = try XCTUnwrap(controller.focusedPaneId)
        XCTAssertNotNil(controller.splitPane(orientation: .horizontal))
        guard case .split(let split) = controller.internalController.rootNode else {
            return XCTFail("Expected a split")
        }
        controller.setContainerFrame(CGRect(x: 0, y: 0, width: 1000, height: 500))
        let delegate = GeometryDelegate()
        controller.delegate = delegate
        let coordinator = SplitContainerView<EmptyView, EmptyView>.Coordinator(
            splitState: split,
            minimumPaneWidth: 1,
            minimumPaneHeight: 1,
            onGeometryChange: { controller.notifyGeometryChange(isDragging: $0) }
        )

        coordinator.trackDividerDrag {
            coordinator.updateDraggedDividerPosition(0.7)
            coordinator.updateDraggedDividerPosition(0.933)
            XCTAssertTrue(delegate.snapshots.isEmpty)
        }

        XCTAssertEqual(delegate.snapshots.count, 1)
        let firstPaneGeometry = try XCTUnwrap(delegate.snapshots.first?.panes.first {
            $0.paneId == firstPane.id.uuidString
        })
        XCTAssertEqual(firstPaneGeometry.frame.width, 933, accuracy: 0.001)

        coordinator.trackDividerDrag {
            coordinator.updateDraggedDividerPosition(0.933)
        }
        XCTAssertEqual(delegate.snapshots.count, 1, "An unchanged divider does not publish geometry")
    }

    func testPassiveResizeAndRestorationDoNotCompleteADividerDrag() throws {
        _ = NSApplication.shared
        let controller = BonsplitController()
        let delegate = GeometryDelegate()
        controller.delegate = delegate
        XCTAssertNotNil(controller.splitPane(orientation: .horizontal))
        XCTAssertEqual(delegate.snapshots.count, 1)
        guard case .split(let split) = controller.internalController.rootNode else {
            return XCTFail("Expected a split")
        }
        let coordinator = SplitContainerView<EmptyView, EmptyView>.Coordinator(
            splitState: split,
            minimumPaneWidth: 1,
            minimumPaneHeight: 1,
            onGeometryChange: { controller.notifyGeometryChange(isDragging: $0) }
        )
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1201, height: 500))
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        let first = NSView()
        splitView.addArrangedSubview(first)
        splitView.addArrangedSubview(NSView())
        splitView.setPosition(400, ofDividerAt: 0)
        splitView.delegate = coordinator
        let availableWidth = splitView.bounds.width - splitView.dividerThickness
        let resize = Notification(name: NSSplitView.didResizeSubviewsNotification, object: splitView)

        coordinator.splitViewDidResizeSubviews(resize)
        XCTAssertEqual(split.dividerPosition, 0.5)
        XCTAssertEqual(first.frame.width, availableWidth * 0.5, accuracy: 1)
        XCTAssertEqual(delegate.snapshots.count, 2, "A passive resize sends one geometry update")

        XCTAssertTrue(controller.setDividerPosition(0.75, forSplit: split.id, fromExternal: true))
        coordinator.syncPosition(split.dividerPosition, in: splitView)
        XCTAssertEqual(first.frame.width, availableWidth * 0.75, accuracy: 1)
        XCTAssertEqual(delegate.snapshots.count, 2, "An external restore sends no geometry update")
    }
}
