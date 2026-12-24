import Observation
import SwiftUI
import XCTest
@testable import Bonsplit

@MainActor
final class TabUpdateAndHostedContentTests: XCTestCase {
    private func tabsChangeCount(
        for pane: PaneState,
        during update: () -> Void
    ) -> Int {
        let changes = ChangeCounter()
        withObservationTracking {
            _ = pane.tabs
        } onChange: {
            changes.count += 1
        }
        update()
        return changes.count
    }

    private final class ChangeCounter: @unchecked Sendable {
        var count = 0
    }

    func testUpdateTabWithUnchangedValuesDoesNotPublish() throws {
        let controller = BonsplitController()
        let tabId = try XCTUnwrap(controller.createTab(title: "Same", icon: "doc"))
        let pane = try XCTUnwrap(controller.internalController.rootNode.allPanes.first)

        let changes = tabsChangeCount(for: pane) {
            controller.updateTab(
                tabId, title: "Same", icon: "doc", isDirty: false, isLoading: false, isPinned: false)
        }

        XCTAssertEqual(changes, 0)
    }

    func testUpdateTabWithChangedValueStillPublishes() throws {
        let controller = BonsplitController()
        let tabId = try XCTUnwrap(controller.createTab(title: "Before", icon: "doc"))
        let pane = try XCTUnwrap(controller.internalController.rootNode.allPanes.first)

        let changes = tabsChangeCount(for: pane) {
            controller.updateTab(tabId, title: "After", isDirty: true)
        }

        XCTAssertEqual(changes, 1)
        XCTAssertEqual(controller.tab(tabId)?.title, "After")
        XCTAssertEqual(controller.tab(tabId)?.isDirty, true)
    }

    private typealias Container = SplitContainerView<Text, Text>

    private func key(nodeID: UUID = UUID(), showSplitButtons: Bool = true) -> Container.HostedContentKey {
        Container.HostedContentKey(
            nodeID: nodeID, isSplit: false, showSplitButtons: showSplitButtons,
            contentViewLifecycle: .recreateOnSwitch, enableAnimations: true, animationDuration: 0.15)
    }

    func testDividerDragKeepsRootViewWhenHostedContentIsUnchanged() {
        let id = UUID()

        XCTAssertFalse(
            Container.shouldReplaceRootView(previous: key(nodeID: id), next: key(nodeID: id), isDragging: true))
    }

    func testDividerDragStillReplacesRootViewWhenHostedContentChanges() {
        let id = UUID()

        XCTAssertTrue(Container.shouldReplaceRootView(previous: key(), next: key(), isDragging: true))
        XCTAssertTrue(
            Container.shouldReplaceRootView(
                previous: key(nodeID: id), next: key(nodeID: id, showSplitButtons: false), isDragging: true))
        XCTAssertTrue(Container.shouldReplaceRootView(previous: nil, next: key(), isDragging: true))
    }

    func testRootViewIsReplacedOutsideDragsBecauseBuildersMayHaveChanged() {
        let id = UUID()

        XCTAssertTrue(
            Container.shouldReplaceRootView(previous: key(nodeID: id), next: key(nodeID: id), isDragging: false))
    }

    func testSplitPaneAnimatedFalseOmitsEntryAnimationOrigin() throws {
        let restored = BonsplitController()
        let restoredRootPane = try XCTUnwrap(restored.focusedPaneId)
        _ = restored.splitPane(restoredRootPane, orientation: .horizontal, animated: false)
        guard case .split(let restoredSplit) = restored.internalController.rootNode else {
            return XCTFail("Expected split root node")
        }
        XCTAssertNil(restoredSplit.animationOrigin)

        let interactive = BonsplitController()
        let interactiveRootPane = try XCTUnwrap(interactive.focusedPaneId)
        _ = interactive.splitPane(interactiveRootPane, orientation: .horizontal)
        guard case .split(let interactiveSplit) = interactive.internalController.rootNode else {
            return XCTFail("Expected split root node")
        }
        XCTAssertEqual(interactiveSplit.animationOrigin, .fromSecond)
    }
}
