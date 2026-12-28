import AppKit
import SwiftUI
import XCTest
@testable import Bonsplit

@MainActor
final class DividerDragGeometryTests: XCTestCase {
    private final class ResizeObserver: NSView, SplitDividerResizeObserver {
        var resizedTo: [NSSize] = []

        func splitDividerDidResize() {
            resizedTo.append(bounds.size)
        }
    }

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
        let splitView = NSSplitView()
        let pane = NSView()
        splitView.addArrangedSubview(pane)
        let resized = ResizeObserver(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let unchanged = ResizeObserver(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        pane.addSubview(resized)
        pane.addSubview(unchanged)

        coordinator.trackDividerDrag(in: splitView) {
            coordinator.updateDraggedDividerPosition(0.7)
            coordinator.updateDraggedDividerPosition(0.933)
            resized.setFrameSize(NSSize(width: 800, height: 300))
            XCTAssertTrue(delegate.snapshots.isEmpty)
            XCTAssertTrue(resized.resizedTo.isEmpty)
        }

        XCTAssertEqual(resized.resizedTo, [NSSize(width: 800, height: 300)])
        XCTAssertTrue(unchanged.resizedTo.isEmpty)
        XCTAssertEqual(delegate.snapshots.count, 1)
        let firstPaneGeometry = try XCTUnwrap(delegate.snapshots.first?.panes.first {
            $0.paneId == firstPane.id.uuidString
        })
        XCTAssertEqual(firstPaneGeometry.frame.width, 933, accuracy: 0.001)

        coordinator.trackDividerDrag(in: splitView) {
            coordinator.updateDraggedDividerPosition(0.933)
        }
        XCTAssertEqual(delegate.snapshots.count, 1, "An unchanged divider does not publish geometry")
        XCTAssertEqual(resized.resizedTo.count, 1)

        coordinator.trackDividerDrag(in: splitView) {
            coordinator.updateDraggedDividerPosition(0.933)
            resized.setFrameSize(NSSize(width: 801, height: 300))
        }
        XCTAssertEqual(delegate.snapshots.count, 1)
        XCTAssertEqual(resized.resizedTo.last, NSSize(width: 801, height: 300))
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
        let first = ResizeObserver()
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
        XCTAssertTrue(first.resizedTo.isEmpty)
    }

    func testAPositionLessThanOnePercentAwayMovesTheDivider() throws {
        let controller = BonsplitController()
        XCTAssertNotNil(controller.splitPane(orientation: .horizontal))
        guard case .split(let split) = controller.internalController.rootNode else {
            return XCTFail("Expected a split")
        }
        let coordinator = SplitContainerView<EmptyView, EmptyView>.Coordinator(
            splitState: split, minimumPaneWidth: 1, minimumPaneHeight: 1, onGeometryChange: nil)
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1201, height: 500))
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        let first = NSView()
        splitView.addArrangedSubview(first)
        splitView.addArrangedSubview(NSView())
        coordinator.syncPosition(0.5, in: splitView)
        XCTAssertEqual(first.frame.width, 600, accuracy: 1)

        coordinator.syncPosition(0.5 + 8 / 1200, in: splitView)

        XCTAssertEqual(first.frame.width, 608, accuracy: 1)
    }

    func testMovingNestedDividersTogetherMovesBoth() throws {
        _ = NSApplication.shared
        let controller = BonsplitController()
        let right = try XCTUnwrap(controller.splitPane(orientation: .horizontal))
        XCTAssertNotNil(controller.splitPane(right, orientation: .vertical))
        guard case .split(let outer) = controller.internalController.rootNode,
            case .split(let inner) = outer.second
        else { return XCTFail("Expected a split inside a split") }
        let host = NSHostingView(rootView: BonsplitView(controller: controller) { _, _ in Color.clear })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func splitViews(in view: NSView) -> [NSSplitView] {
            ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splitViews)
        }
        func ratios() -> [Double] {
            splitViews(in: host).map { split in
                let size = split.arrangedSubviews[0].frame.size
                return split.isVertical
                    ? size.width / split.bounds.width : size.height / split.bounds.height
            }
        }
        func move(outerTo outerRatio: CGFloat, innerTo innerRatio: CGFloat) {
            controller.setDividerPosition(outerRatio, forSplit: outer.id, fromExternal: true)
            controller.setDividerPosition(innerRatio, forSplit: inner.id, fromExternal: true)
            let deadline = Date().addingTimeInterval(0.3)
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }

        move(outerTo: 0.7, innerTo: 0.25)
        let skewed = ratios()
        XCTAssertEqual(skewed.count, 2)
        XCTAssertEqual(skewed[0], 0.7, accuracy: 0.005)
        XCTAssertEqual(skewed[1], 0.25, accuracy: 0.005)

        move(outerTo: 0.5, innerTo: 0.5)
        let even = ratios()
        XCTAssertEqual(even[0], 0.5, accuracy: 0.005)
        XCTAssertEqual(even[1], 0.5, accuracy: 0.005)
    }
}
