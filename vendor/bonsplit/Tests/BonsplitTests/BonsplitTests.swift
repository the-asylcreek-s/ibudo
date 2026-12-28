import XCTest
@testable import Bonsplit
import AppKit
import SwiftUI

final class BonsplitTests: XCTestCase {
    @MainActor
    private final class LayoutProbeView: NSView {
        private(set) var sizeChangeCount = 0
        private(set) var originChangeCount = 0

        override func setFrameSize(_ newSize: NSSize) {
            if frame.size != newSize {
                sizeChangeCount += 1
            }
            super.setFrameSize(newSize)
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            if frame.origin != newOrigin {
                originChangeCount += 1
            }
            super.setFrameOrigin(newOrigin)
        }
    }

    @MainActor
    private struct LayoutProbeRepresentable: NSViewRepresentable {
        let probeView: LayoutProbeView

        func makeNSView(context: Context) -> LayoutProbeView {
            probeView
        }

        func updateNSView(_ nsView: LayoutProbeView, context: Context) {}
    }

    @MainActor
    private final class ScrollProbeView: NSView {
        private(set) var scrollEventCount = 0
        var onScroll: (() -> Void)?

        override func scrollWheel(with event: NSEvent) {
            scrollEventCount += 1
            onScroll?()
        }
    }

    @MainActor
    private struct ScrollProbeRepresentable: NSViewRepresentable {
        let probeView: ScrollProbeView

        func makeNSView(context: Context) -> ScrollProbeView {
            probeView
        }

        func updateNSView(_ nsView: ScrollProbeView, context: Context) {}
    }

    @MainActor
    private final class DropZoneModel: ObservableObject {
        @Published var zone: DropZone?
    }

    @MainActor
    private struct PaneDropInteractionHarness: View {
        @ObservedObject var model: DropZoneModel
        let probeView: LayoutProbeView

        var body: some View {
            PaneDropInteractionContainer(activeDropZone: model.zone) {
                LayoutProbeRepresentable(probeView: probeView)
            } dropLayer: { _ in
                Color.clear
            }
        }
    }

    private final class TabContextActionDelegateSpy: BonsplitDelegate {
        var action: TabContextAction?
        var tabId: TabID?
        var paneId: PaneID?

        func splitTabBar(_ controller: BonsplitController, didRequestTabContextAction action: TabContextAction, for tab: Bonsplit.Tab, inPane pane: PaneID) {
            self.action = action
            self.tabId = tab.id
            self.paneId = pane
        }
    }

    private final class NewTabRequestDelegateSpy: BonsplitDelegate {
        var requestedKind: String?
        var requestedPaneId: PaneID?

        func splitTabBar(_ controller: BonsplitController, didRequestNewTab kind: String, inPane pane: PaneID) {
            requestedKind = kind
            requestedPaneId = pane
        }
    }

    @MainActor
    func testControllerCreation() {
        let controller = BonsplitController()
        XCTAssertNotNil(controller.focusedPaneId)
    }

    @MainActor
    func testTabCreation() {
        let controller = BonsplitController()
        let tabId = controller.createTab(title: "Test Tab", icon: "doc")
        XCTAssertNotNil(tabId)
    }

    @MainActor
    func testTabRetrieval() {
        let controller = BonsplitController()
        let tabId = controller.createTab(title: "Test Tab", icon: "doc")!
        let tab = controller.tab(tabId)
        XCTAssertEqual(tab?.title, "Test Tab")
        XCTAssertEqual(tab?.icon, "doc")
    }

    @MainActor
    func testTabUpdate() {
        let controller = BonsplitController()
        let tabId = controller.createTab(title: "Original", icon: "doc")!

        controller.updateTab(tabId, title: "Updated", isDirty: true)

        let tab = controller.tab(tabId)
        XCTAssertEqual(tab?.title, "Updated")
        XCTAssertEqual(tab?.isDirty, true)
    }

    @MainActor
    func testUpdateTabSetsAndClearsStatusGlyph() {
        let controller = BonsplitController()
        let tabId = controller.createTab(title: "Test Tab", icon: "doc")!
        XCTAssertNil(controller.tab(tabId)?.statusGlyph)

        controller.updateTab(tabId, statusGlyph: .some(.ring(percent: 40, tone: .warning)))
        XCTAssertEqual(controller.tab(tabId)?.statusGlyph, .ring(percent: 40, tone: .warning))

        controller.updateTab(tabId, title: "Renamed")
        XCTAssertEqual(controller.tab(tabId)?.statusGlyph, .ring(percent: 40, tone: .warning))

        controller.updateTab(tabId, statusGlyph: .some(nil))
        XCTAssertNil(controller.tab(tabId)?.statusGlyph)
    }

    @MainActor
    func testTabClose() {
        let controller = BonsplitController()
        let tabId = controller.createTab(title: "Test Tab", icon: "doc")!

        let closed = controller.closeTab(tabId)

        XCTAssertTrue(closed)
        XCTAssertNil(controller.tab(tabId))
    }

    @MainActor
    func testCloseSelectedTabKeepsIndexStableWhenPossible() {
        do {
            let config = BonsplitConfiguration(newTabPosition: .end)
            let controller = BonsplitController(configuration: config)

            let tab0 = controller.createTab(title: "0")!
            let tab1 = controller.createTab(title: "1")!
            let tab2 = controller.createTab(title: "2")!

            let pane = controller.focusedPaneId!

            controller.selectTab(tab1)
            XCTAssertEqual(controller.selectedTab(inPane: pane)?.id, tab1)

            _ = controller.closeTab(tab1)

            // Order is [0,1,2] and 1 was selected; after close we should select 2 (same index).
            XCTAssertEqual(controller.selectedTab(inPane: pane)?.id, tab2)
            XCTAssertNotNil(controller.tab(tab0))
        }

        do {
            let config = BonsplitConfiguration(newTabPosition: .end)
            let controller = BonsplitController(configuration: config)

            let tab0 = controller.createTab(title: "0")!
            let tab1 = controller.createTab(title: "1")!
            let tab2 = controller.createTab(title: "2")!

            let pane = controller.focusedPaneId!

            controller.selectTab(tab2)
            XCTAssertEqual(controller.selectedTab(inPane: pane)?.id, tab2)

            _ = controller.closeTab(tab2)

            // Closing last should select previous.
            XCTAssertEqual(controller.selectedTab(inPane: pane)?.id, tab1)
            XCTAssertNotNil(controller.tab(tab0))
        }
    }

    @MainActor
    func testConfiguration() {
        let config = BonsplitConfiguration(
            allowSplits: false,
            allowCloseTabs: true
        )
        let controller = BonsplitController(configuration: config)

        XCTAssertFalse(controller.configuration.allowSplits)
        XCTAssertTrue(controller.configuration.allowCloseTabs)
    }

    func testDefaultSplitButtonTooltips() {
        let defaults = BonsplitConfiguration.SplitButtonTooltips.default
        XCTAssertEqual(defaults.newTerminal, "New Terminal")
        XCTAssertEqual(defaults.newBrowser, "New Browser")
        XCTAssertEqual(defaults.splitRight, "Split Right")
        XCTAssertEqual(defaults.splitDown, "Split Down")
    }

    @MainActor
    func testConfigurationAcceptsCustomSplitButtonTooltips() {
        let customTooltips = BonsplitConfiguration.SplitButtonTooltips(
            newTerminal: "Terminal (⌘T)",
            newBrowser: "Browser (⌘⇧L)",
            splitRight: "Split Right (⌘D)",
            splitDown: "Split Down (⌘⇧D)"
        )
        let config = BonsplitConfiguration(
            appearance: .init(
                splitButtonTooltips: customTooltips
            )
        )
        let controller = BonsplitController(configuration: config)

        XCTAssertEqual(controller.configuration.appearance.splitButtonTooltips, customTooltips)
    }

    func testChromeBackgroundHexOverrideParsesForPaneBackground() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#FDF6E3")
        )
        let color = TabBarColors.nsColorPaneBackground(for: appearance).usingColorSpace(.sRGB)!

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        XCTAssertEqual(Int(round(red * 255)), 253)
        XCTAssertEqual(Int(round(green * 255)), 246)
        XCTAssertEqual(Int(round(blue * 255)), 227)
        XCTAssertEqual(Int(round(alpha * 255)), 255)
    }

    func testChromeBorderHexOverrideParsesForSeparatorColor() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#272822", borderHex: "#112233")
        )
        let color = TabBarColors.nsColorSeparator(for: appearance).usingColorSpace(.sRGB)!

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        XCTAssertEqual(Int(round(red * 255)), 17)
        XCTAssertEqual(Int(round(green * 255)), 34)
        XCTAssertEqual(Int(round(blue * 255)), 51)
        XCTAssertEqual(Int(round(alpha * 255)), 255)
    }

    func testInvalidChromeBackgroundHexFallsBackToPaneDefaultColor() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#ZZZZZZ")
        )
        let resolved = TabBarColors.nsColorPaneBackground(for: appearance).usingColorSpace(.sRGB)!
        let fallback = NSColor.textBackgroundColor.usingColorSpace(.sRGB)!

        var rr: CGFloat = 0
        var rg: CGFloat = 0
        var rb: CGFloat = 0
        var ra: CGFloat = 0
        resolved.getRed(&rr, green: &rg, blue: &rb, alpha: &ra)

        var fr: CGFloat = 0
        var fg: CGFloat = 0
        var fb: CGFloat = 0
        var fa: CGFloat = 0
        fallback.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)

        XCTAssertEqual(rr, fr, accuracy: 0.0001)
        XCTAssertEqual(rg, fg, accuracy: 0.0001)
        XCTAssertEqual(rb, fb, accuracy: 0.0001)
        XCTAssertEqual(ra, fa, accuracy: 0.0001)
    }

    func testPartiallyInvalidChromeBackgroundHexFallsBackToPaneDefaultColor() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#FF000G")
        )
        let resolved = TabBarColors.nsColorPaneBackground(for: appearance).usingColorSpace(.sRGB)!
        let fallback = NSColor.textBackgroundColor.usingColorSpace(.sRGB)!

        var rr: CGFloat = 0
        var rg: CGFloat = 0
        var rb: CGFloat = 0
        var ra: CGFloat = 0
        resolved.getRed(&rr, green: &rg, blue: &rb, alpha: &ra)

        var fr: CGFloat = 0
        var fg: CGFloat = 0
        var fb: CGFloat = 0
        var fa: CGFloat = 0
        fallback.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)

        XCTAssertEqual(rr, fr, accuracy: 0.0001)
        XCTAssertEqual(rg, fg, accuracy: 0.0001)
        XCTAssertEqual(rb, fb, accuracy: 0.0001)
        XCTAssertEqual(ra, fa, accuracy: 0.0001)
    }

    func testInactiveTextUsesLightForegroundOnDarkCustomChromeBackground() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#272822")
        )
        let color = TabBarColors.nsColorInactiveText(for: appearance).usingColorSpace(.sRGB)!

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        XCTAssertGreaterThan(red, 0.5)
        XCTAssertGreaterThan(green, 0.5)
        XCTAssertGreaterThan(blue, 0.5)
        XCTAssertGreaterThan(alpha, 0.6)
    }

    func testSplitActionPressedStateUsesHigherContrast() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#272822")
        )

        let idleIcon = TabBarColors.nsColorSplitActionIcon(for: appearance, isPressed: false).usingColorSpace(.sRGB)!
        let pressedIcon = TabBarColors.nsColorSplitActionIcon(for: appearance, isPressed: true).usingColorSpace(.sRGB)!

        var idleAlpha: CGFloat = 0
        idleIcon.getRed(nil, green: nil, blue: nil, alpha: &idleAlpha)
        var pressedAlpha: CGFloat = 0
        pressedIcon.getRed(nil, green: nil, blue: nil, alpha: &pressedAlpha)

        XCTAssertGreaterThan(pressedAlpha, idleAlpha)
    }

    @MainActor
    func testMoveTabNoopAfterItself() {
        let t0 = TabItem(title: "0")
        let t1 = TabItem(title: "1")
        let pane = PaneState(tabs: [t0, t1], selectedTabId: t1.id)

        // Dragging the last tab to the right corresponds to moving it to `tabs.count`,
        // which should be treated as a no-op.
        pane.moveTab(from: 1, to: 2)
        XCTAssertEqual(pane.tabs.map(\.id), [t0.id, t1.id])
        XCTAssertEqual(pane.selectedTabId, t1.id)

        // Still allow real moves.
        pane.moveTab(from: 0, to: 2)
        XCTAssertEqual(pane.tabs.map(\.id), [t1.id, t0.id])
        XCTAssertEqual(pane.selectedTabId, t1.id)
    }

    @MainActor
    func testPinnedTabInsertionsStayAheadOfUnpinnedTabs() {
        let unpinnedA = TabItem(title: "A", isPinned: false)
        let unpinnedB = TabItem(title: "B", isPinned: false)
        let pinned = TabItem(title: "Pinned", isPinned: true)
        let pane = PaneState(tabs: [unpinnedA, unpinnedB], selectedTabId: unpinnedA.id)

        pane.insertTab(pinned, at: 2)

        XCTAssertEqual(pane.tabs.map(\.isPinned), [true, false, false])
        XCTAssertEqual(pane.tabs.first?.id, pinned.id)
    }

    @MainActor
    func testMovingUnpinnedTabCannotCrossPinnedBoundary() {
        let pinnedA = TabItem(title: "Pinned A", isPinned: true)
        let pinnedB = TabItem(title: "Pinned B", isPinned: true)
        let unpinnedA = TabItem(title: "A", isPinned: false)
        let unpinnedB = TabItem(title: "B", isPinned: false)
        let pane = PaneState(
            tabs: [pinnedA, pinnedB, unpinnedA, unpinnedB],
            selectedTabId: unpinnedB.id
        )

        // Attempt to move an unpinned tab ahead of pinned tabs; move should clamp to
        // the first unpinned position.
        pane.moveTab(from: 3, to: 0)

        XCTAssertEqual(pane.tabs.map(\.id), [pinnedA.id, pinnedB.id, unpinnedB.id, unpinnedA.id])
        XCTAssertEqual(pane.tabs.prefix(2).allSatisfy(\.isPinned), true)
        XCTAssertEqual(pane.tabs.suffix(2).allSatisfy { !$0.isPinned }, true)
    }

    @MainActor
    func testCreateTabStoresKindAndPinnedState() {
        let controller = BonsplitController()
        let tabId = controller.createTab(
            title: "Browser",
            icon: "globe",
            kind: "browser",
            isPinned: true
        )!

        let tab = controller.tab(tabId)
        XCTAssertEqual(tab?.kind, "browser")
        XCTAssertEqual(tab?.isPinned, true)
    }

    @MainActor
    func testCreateAndUpdateTabCustomTitleFlag() {
        let controller = BonsplitController()
        let tabId = controller.createTab(
            title: "Infra",
            hasCustomTitle: true
        )!

        XCTAssertEqual(controller.tab(tabId)?.hasCustomTitle, true)

        controller.updateTab(tabId, hasCustomTitle: false)
        XCTAssertEqual(controller.tab(tabId)?.hasCustomTitle, false)
    }

    @MainActor
    func testSplitPaneWithOptionalTabPreservesCustomTitleFlag() {
        let controller = BonsplitController()
        _ = controller.createTab(title: "Base")
        let sourcePaneId = controller.focusedPaneId!
        let customTab = Bonsplit.Tab(title: "Custom", hasCustomTitle: true)

        guard let newPaneId = controller.splitPane(sourcePaneId, orientation: .horizontal, withTab: customTab) else {
            return XCTFail("Expected splitPane to return new pane")
        }
        let inserted = controller.tabs(inPane: newPaneId).first(where: { $0.id == customTab.id })
        XCTAssertEqual(inserted?.hasCustomTitle, true)
    }

    @MainActor
    func testSplitPaneWithInsertSidePreservesCustomTitleFlag() {
        let controller = BonsplitController()
        _ = controller.createTab(title: "Base")
        let sourcePaneId = controller.focusedPaneId!
        let customTab = Bonsplit.Tab(title: "Custom", hasCustomTitle: true)

        guard let newPaneId = controller.splitPane(
            sourcePaneId,
            orientation: .vertical,
            withTab: customTab,
            insertFirst: true
        ) else {
            return XCTFail("Expected splitPane(insertFirst:) to return new pane")
        }
        let inserted = controller.tabs(inPane: newPaneId).first(where: { $0.id == customTab.id })
        XCTAssertEqual(inserted?.hasCustomTitle, true)
    }

    @MainActor
    func testTogglePaneZoomTracksState() {
        let controller = BonsplitController()
        guard let originalPane = controller.focusedPaneId else {
            return XCTFail("Expected focused pane")
        }

        // Single-pane layouts cannot be zoomed.
        XCTAssertFalse(controller.togglePaneZoom(inPane: originalPane))
        XCTAssertNil(controller.zoomedPaneId)

        guard controller.splitPane(originalPane, orientation: .horizontal) != nil else {
            return XCTFail("Expected splitPane to create a new pane")
        }

        XCTAssertTrue(controller.togglePaneZoom(inPane: originalPane))
        XCTAssertEqual(controller.zoomedPaneId, originalPane)
        XCTAssertTrue(controller.isSplitZoomed)

        XCTAssertTrue(controller.togglePaneZoom(inPane: originalPane))
        XCTAssertNil(controller.zoomedPaneId)
        XCTAssertFalse(controller.isSplitZoomed)
    }

    @MainActor
    func testSplitClearsExistingPaneZoom() {
        let controller = BonsplitController()
        guard let originalPane = controller.focusedPaneId else {
            return XCTFail("Expected focused pane")
        }

        guard let secondPane = controller.splitPane(originalPane, orientation: .horizontal) else {
            return XCTFail("Expected splitPane to create a new pane")
        }

        XCTAssertTrue(controller.togglePaneZoom(inPane: secondPane))
        XCTAssertEqual(controller.zoomedPaneId, secondPane)

        _ = controller.splitPane(secondPane, orientation: .vertical)
        XCTAssertNil(controller.zoomedPaneId, "Splitting should reset zoom state")
    }

    @MainActor
    func testRequestTabContextActionForwardsToDelegate() {
        let controller = BonsplitController()
        let pane = controller.focusedPaneId!
        let tabId = controller.createTab(title: "Test", kind: "browser")!
        let spy = TabContextActionDelegateSpy()
        controller.delegate = spy

        controller.requestTabContextAction(.reload, for: tabId, inPane: pane)

        XCTAssertEqual(spy.action, .reload)
        XCTAssertEqual(spy.tabId, tabId)
        XCTAssertEqual(spy.paneId, pane)
    }

    @MainActor
    func testRequestTabContextActionForwardsMarkAsReadToDelegate() {
        let controller = BonsplitController()
        let pane = controller.focusedPaneId!
        let tabId = controller.createTab(title: "Test", kind: "terminal")!
        let spy = TabContextActionDelegateSpy()
        controller.delegate = spy

        controller.requestTabContextAction(.markAsRead, for: tabId, inPane: pane)

        XCTAssertEqual(spy.action, .markAsRead)
        XCTAssertEqual(spy.tabId, tabId)
        XCTAssertEqual(spy.paneId, pane)
    }

    @MainActor
    func testDoubleClickingEmptyTrailingTabBarSpaceRequestsNewTerminalTab() {
        let appearance = BonsplitConfiguration.Appearance(showSplitButtons: false)
        let configuration = BonsplitConfiguration(appearance: appearance)
        let controller = BonsplitController(configuration: configuration)
        let pane = controller.internalController.rootNode.allPanes.first!
        let spy = NewTabRequestDelegateSpy()
        controller.delegate = spy

        let hostingView = NSHostingView(
            rootView: TabBarView(controller: controller, pane: pane, isFocused: true, showSplitButtons: false)
                .environment(controller)
                .environment(controller.internalController)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 60),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        guard let contentView = window.contentView else {
            XCTFail("Expected content view")
            return
        }

        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)

        window.makeKeyAndOrderFront(nil)
        contentView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        let clickPoint = NSPoint(x: hostingView.bounds.maxX - 12, y: hostingView.bounds.midY)
        guard let event = try? makeLeftMouseDownEvent(in: hostingView, at: clickPoint, clickCount: 2) else {
            XCTFail("Expected mouse event")
            return
        }
        NSApp.sendEvent(event)

        XCTAssertEqual(spy.requestedKind, "terminal")
        XCTAssertEqual(spy.requestedPaneId, pane.id)
    }

    func testIconSaturationKeepsRasterFaviconInColorWhenInactive() {
        XCTAssertEqual(
            TabItemStyling.iconSaturation(hasRasterIcon: true, tabSaturation: 0.0),
            1.0
        )
    }

    func testIconSaturationStillDesaturatesSymbolIconsWhenInactive() {
        XCTAssertEqual(
            TabItemStyling.iconSaturation(hasRasterIcon: false, tabSaturation: 0.0),
            0.0
        )
    }

    func testResolvedFaviconImageUsesIncomingDataWhenDecodable() {
        let existing = NSImage(size: NSSize(width: 12, height: 12))
        let incoming = NSImage(size: NSSize(width: 16, height: 16))
        incoming.lockFocus()
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 16, height: 16)).fill()
        incoming.unlockFocus()
        let data = incoming.tiffRepresentation

        let resolved = TabItemStyling.resolvedFaviconImage(existing: existing, incomingData: data)
        XCTAssertNotNil(resolved)
        XCTAssertFalse(resolved === existing)
    }

    func testResolvedFaviconImageKeepsExistingImageWhenIncomingDataIsInvalid() {
        let existing = NSImage(size: NSSize(width: 16, height: 16))
        let invalidData = Data([0x00, 0x11, 0x22, 0x33])

        let resolved = TabItemStyling.resolvedFaviconImage(existing: existing, incomingData: invalidData)
        XCTAssertTrue(resolved === existing)
    }

    func testResolvedFaviconImageClearsWhenIncomingDataIsNil() {
        let existing = NSImage(size: NSSize(width: 16, height: 16))
        let resolved = TabItemStyling.resolvedFaviconImage(existing: existing, incomingData: nil)
        XCTAssertNil(resolved)
    }

    func testTabControlShortcutHintPolicyMatchesConfiguredModifiers() {
        withShortcutHintDefaultsSuite { defaults in
            defaults.set(true, forKey: TabControlShortcutHintPolicy.showHintsOnCommandHoldKey)

            XCTAssertNotNil(TabControlShortcutHintPolicy.hintModifier(for: [.control], defaults: defaults))
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [], defaults: defaults))
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.control, .shift], defaults: defaults))
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.command], defaults: defaults))

            defaults.set(
                shortcutData(
                    key: "1",
                    command: true,
                    shift: false,
                    option: true,
                    control: false
                ),
                forKey: "shortcut.selectSurfaceByNumber"
            )

            let custom = TabControlShortcutHintPolicy.hintModifier(for: [.command, .option], defaults: defaults)
            XCTAssertEqual(custom?.symbol, "⌥⌘")
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.control], defaults: defaults))
        }
    }

    func testTabControlShortcutHintPolicyCanDisableHoldHints() {
        withShortcutHintDefaultsSuite { defaults in
            defaults.set(false, forKey: TabControlShortcutHintPolicy.showHintsOnCommandHoldKey)

            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.control], defaults: defaults))
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.command], defaults: defaults))
        }
    }

    func testTabControlShortcutHintPolicyDefaultsToShowingHoldHints() {
        withShortcutHintDefaultsSuite { defaults in
            defaults.removeObject(forKey: TabControlShortcutHintPolicy.showHintsOnCommandHoldKey)

            XCTAssertEqual(TabControlShortcutHintPolicy.hintModifier(for: [.control], defaults: defaults)?.symbol, "⌃")
            XCTAssertNil(TabControlShortcutHintPolicy.hintModifier(for: [.command], defaults: defaults))
        }
    }

    func testTabControlShortcutHintsAreScopedToCurrentKeyWindow() {
        withShortcutHintDefaultsSuite { defaults in
            defaults.set(true, forKey: TabControlShortcutHintPolicy.showHintsOnCommandHoldKey)

            XCTAssertTrue(
                TabControlShortcutHintPolicy.shouldShowHints(
                    for: [.control],
                    hostWindowNumber: 42,
                    hostWindowIsKey: true,
                    eventWindowNumber: 42,
                    keyWindowNumber: 42,
                    defaults: defaults
                )
            )

            XCTAssertFalse(
                TabControlShortcutHintPolicy.shouldShowHints(
                    for: [.control],
                    hostWindowNumber: 42,
                    hostWindowIsKey: true,
                    eventWindowNumber: 7,
                    keyWindowNumber: 42,
                    defaults: defaults
                )
            )

            XCTAssertFalse(
                TabControlShortcutHintPolicy.shouldShowHints(
                    for: [.control],
                    hostWindowNumber: 42,
                    hostWindowIsKey: false,
                    eventWindowNumber: 42,
                    keyWindowNumber: 42,
                    defaults: defaults
                )
            )
        }
    }

    func testTabControlShortcutHintsFallbackToKeyWindowWhenEventWindowMissing() {
        withShortcutHintDefaultsSuite { defaults in
            defaults.set(true, forKey: TabControlShortcutHintPolicy.showHintsOnCommandHoldKey)

            XCTAssertTrue(
                TabControlShortcutHintPolicy.shouldShowHints(
                    for: [.control],
                    hostWindowNumber: 42,
                    hostWindowIsKey: true,
                    eventWindowNumber: nil,
                    keyWindowNumber: 42,
                    defaults: defaults
                )
            )

            XCTAssertFalse(
                TabControlShortcutHintPolicy.shouldShowHints(
                    for: [.control],
                    hostWindowNumber: 42,
                    hostWindowIsKey: true,
                    eventWindowNumber: nil,
                    keyWindowNumber: 7,
                    defaults: defaults
                )
            )
        }
    }

    func testSelectedTabNeverShowsHoverBackground() {
        XCTAssertFalse(
            TabItemStyling.shouldShowHoverBackground(isHovered: true, isSelected: true)
        )
        XCTAssertTrue(
            TabItemStyling.shouldShowHoverBackground(isHovered: true, isSelected: false)
        )
        XCTAssertFalse(
            TabItemStyling.shouldShowHoverBackground(isHovered: false, isSelected: false)
        )
    }

    func testTabBarSeparatorSegmentsClampGapIntoBounds() {
        var segments = TabBarStyling.separatorSegments(totalWidth: 100, gap: -20...40)
        XCTAssertEqual(segments.left, 0, accuracy: 0.0001)
        XCTAssertEqual(segments.right, 60, accuracy: 0.0001)

        segments = TabBarStyling.separatorSegments(totalWidth: 100, gap: 25...120)
        XCTAssertEqual(segments.left, 25, accuracy: 0.0001)
        XCTAssertEqual(segments.right, 0, accuracy: 0.0001)

        segments = TabBarStyling.separatorSegments(totalWidth: 100, gap: nil)
        XCTAssertEqual(segments.left, 100, accuracy: 0.0001)
        XCTAssertEqual(segments.right, 0, accuracy: 0.0001)
    }

    func testOnlyStackedPanesAreMarkedAsStacked() {
        let top = PaneState(tabs: [TabItem(title: "top")])
        let bottom = PaneState(tabs: [TabItem(title: "bottom")])
        let right = PaneState(tabs: [TabItem(title: "right"), TabItem(title: "second")])
        let stack = SplitNode.split(
            SplitState(orientation: .vertical, first: .pane(top), second: .pane(bottom)))
        let root = SplitNode.split(
            SplitState(orientation: .horizontal, first: stack, second: .pane(right)))

        XCTAssertTrue(TabBarStyling.isStacked(top.id, in: root))
        XCTAssertTrue(TabBarStyling.isStacked(bottom.id, in: root))
        XCTAssertFalse(TabBarStyling.isStacked(right.id, in: root), "full height beside a stack")
        XCTAssertFalse(TabBarStyling.isStacked(right.id, in: .pane(right)))
    }

    @MainActor
    func testOnlySplitsWithoutFocusAreUnfocused() {
        let left = PaneState(tabs: [TabItem(title: "left")])
        let right = PaneState(tabs: [TabItem(title: "right")])
        let controller = SplitViewController(
            rootNode: .split(
                SplitState(orientation: .horizontal, first: .pane(left), second: .pane(right))))
        controller.focusPane(left.id)
        XCTAssertFalse(controller.isUnfocusedSplit(left.id))
        XCTAssertTrue(controller.isUnfocusedSplit(right.id))

        controller.keyboardFocusedPaneId = nil
        XCTAssertFalse(controller.isUnfocusedSplit(left.id), "the keyboard is in a sidebar")

        controller.togglePaneZoom(left.id)
        XCTAssertFalse(controller.isUnfocusedSplit(right.id), "only the zoomed pane is on screen")
        controller.focusPane(left.id)
        XCTAssertEqual(controller.zoomedPaneId, left.id)
        controller.focusPane(right.id)
        XCTAssertNil(controller.zoomedPaneId, "focusing a hidden pane brings it back on screen")
    }

    func testGroupedTabsPartToShowWhereAReorderedTabWouldLand() {
        func offsets(source: Int, target: Int) -> [CGFloat] {
            (0..<4).map { TabBarStyling.partingOffset(index: $0, source: source, target: target, width: 10) }
        }
        // Tab 0 held before tab 3: tabs 1 and 2 close up behind it.
        XCTAssertEqual(offsets(source: 0, target: 3), [0, -10, -10, 0])
        // Tab 3 held before tab 1: tabs 1 and 2 step aside.
        XCTAssertEqual(offsets(source: 3, target: 1), [0, 10, 10, 0])
        // Held over its own slot, on either side, nothing moves.
        XCTAssertEqual(offsets(source: 2, target: 2), [0, 0, 0, 0])
        XCTAssertEqual(offsets(source: 2, target: 3), [0, 0, 0, 0])
    }

    @MainActor
    func testPaneDropOverlayDoesNotResizeHostedContentDuringHover() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        guard let contentView = window.contentView else {
            XCTFail("Expected content view")
            return
        }

        let model = DropZoneModel()
        let probeView = LayoutProbeView(frame: .zero)
        let hostingView = NSHostingView(
            rootView: PaneDropInteractionHarness(
                model: model,
                probeView: probeView
            )
        )
        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)

        window.makeKeyAndOrderFront(nil)
        contentView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        let initialFrame = probeView.frame
        let initialSizeChanges = probeView.sizeChangeCount
        let initialOriginChanges = probeView.originChangeCount

        model.zone = .left
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        XCTAssertEqual(probeView.frame, initialFrame)
        XCTAssertEqual(
            probeView.sizeChangeCount,
            initialSizeChanges,
            "Drag-hover overlays must not resize the hosted pane content"
        )
        XCTAssertEqual(
            probeView.originChangeCount,
            initialOriginChanges,
            "Drag-hover overlays must not move the hosted pane content"
        )

        model.zone = .bottom
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        XCTAssertEqual(probeView.frame, initialFrame)
        XCTAssertEqual(
            probeView.sizeChangeCount,
            initialSizeChanges,
            "Switching hover targets should keep the hosted pane geometry stable"
        )
        XCTAssertEqual(
            probeView.originChangeCount,
            initialOriginChanges,
            "Switching hover targets should not reposition the hosted pane content"
        )
    }

    @MainActor
    func testPaneBodyClickClaimsResponderAnchorBeforeRequestingFocus() throws {
        let appearance = BonsplitConfiguration.Appearance(showSplitButtons: false)
        let configuration = BonsplitConfiguration(appearance: appearance)
        let controller = BonsplitController(configuration: configuration)
        _ = controller.createTab(title: "Terminal", kind: "terminal")
        let terminalPane = try XCTUnwrap(controller.focusedPaneId)
        let previewPane = try XCTUnwrap(
            controller.splitPane(
                terminalPane,
                orientation: .horizontal,
                withTab: Tab(title: "README.md", kind: "filePreview")
            )
        )
        controller.focusPane(terminalPane)

        var focusRequests: [PaneID] = []
        controller.onPaneFocusRequest = { paneID in
            focusRequests.append(paneID)
            controller.keyboardFocusedPaneId = paneID
            return false
        }

        let hostingView = NSHostingView(
            rootView: BonsplitView(controller: controller) { tab, _ in
                Text(tab.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } emptyPane: { _ in
                Color.clear
            }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        let contentView = try XCTUnwrap(window.contentView)
        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)

        let nativeInput = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        contentView.addSubview(nativeInput)
        window.makeKeyAndOrderFront(nil)
        contentView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(nativeInput))
        XCTAssertTrue(window.firstResponder === nativeInput)

        let previewGeometry = try XCTUnwrap(
            controller.layoutSnapshot().panes.first { $0.paneId == previewPane.id.uuidString }
        )
        XCTAssertGreaterThan(previewGeometry.frame.width, 0)
        XCTAssertGreaterThan(previewGeometry.frame.height, 0)
        let previewCenter = NSPoint(
            x: previewGeometry.frame.x + previewGeometry.frame.width * 0.5,
            y: previewGeometry.frame.y + previewGeometry.frame.height * 0.5
        )
        let terminalGeometry = try XCTUnwrap(
            controller.layoutSnapshot().panes.first { $0.paneId == terminalPane.id.uuidString }
        )
        let terminalCenter = NSPoint(
            x: terminalGeometry.frame.x + terminalGeometry.frame.width * 0.5,
            y: terminalGeometry.frame.y + terminalGeometry.frame.height * 0.5
        )
        let focusBridges = paneInteractionFocusViews(in: hostingView)
        XCTAssertEqual(focusBridges.count, 1)
        let focusBridge = try XCTUnwrap(
            focusBridges.min { lhs, rhs in
                distance(from: hostingView.convert(lhs.bounds.center, from: lhs), to: previewCenter)
                    < distance(from: hostingView.convert(rhs.bounds.center, from: rhs), to: previewCenter)
            }
        )
        XCTAssert(
            distance(from: hostingView.convert(focusBridge.bounds.center, from: focusBridge), to: previewCenter)
                < distance(from: hostingView.convert(focusBridge.bounds.center, from: focusBridge), to: terminalCenter)
        )
        XCTAssertTrue(focusBridge.acceptsFirstResponder)
        XCTAssertTrue(focusBridge.canBecomeKeyView)
        XCTAssertTrue(window.makeFirstResponder(focusBridge))
        _ = controller.onPaneFocusRequest?(previewPane)

        XCTAssertEqual(focusRequests, [previewPane])
        XCTAssertEqual(controller.keyboardFocusedPaneId, previewPane)
        XCTAssertFalse(window.firstResponder === nativeInput)
        XCTAssertFalse(window.firstResponder is NSTextInputClient)
    }

    @MainActor
    func testScrollInUnfocusedPreviewIsPassiveAndStillReachesContent() throws {
        let controller = BonsplitController()
        _ = controller.createTab(title: "Terminal", kind: "terminal")
        let terminalPane = try XCTUnwrap(controller.focusedPaneId)
        let previewPane = try XCTUnwrap(
            controller.splitPane(
                terminalPane,
                orientation: .horizontal,
                withTab: Tab(title: "README.md", kind: "filePreview")
            )
        )
        controller.focusPane(terminalPane)
        let focusedPaneBefore = controller.focusedPaneId
        let keyboardFocusedPaneBefore = controller.keyboardFocusedPaneId
        let scrollProbe = ScrollProbeView(frame: .zero)
        var focusRequests: [PaneID] = []
        controller.onPaneFocusRequest = { paneID in
            focusRequests.append(paneID)
            return true
        }

        let hostingView = NSHostingView(
            rootView: BonsplitView(controller: controller) { tab, _ in
                if tab.kind == "filePreview" {
                    AnyView(ScrollProbeRepresentable(probeView: scrollProbe))
                } else {
                    AnyView(Color.clear)
                }
            } emptyPane: { _ in
                AnyView(Color.clear)
            }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        let contentView = try XCTUnwrap(window.contentView)
        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)
        let nativeInput = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        contentView.addSubview(nativeInput)
        window.makeKeyAndOrderFront(nil)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            contentView.layoutSubtreeIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            if scrollProbe.window === window
                && scrollProbe.bounds.width > 0
                && scrollProbe.bounds.height > 0
            {
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
        guard scrollProbe.window === window
            && scrollProbe.bounds.width > 0
            && scrollProbe.bounds.height > 0
        else {
            XCTFail("Preview content did not lay out in its window")
            return
        }

        XCTAssertTrue(scrollProbe.window === window)
        XCTAssertGreaterThan(scrollProbe.bounds.width, 0)
        XCTAssertGreaterThan(scrollProbe.bounds.height, 0)
        XCTAssertTrue(window.makeFirstResponder(nativeInput))
        let firstResponderBefore = window.firstResponder
        let previewCenter = scrollProbe.convert(scrollProbe.bounds.center, to: nil)
        let scrollExpectation = expectation(description: "scroll reaches preview content")
        scrollProbe.onScroll = { scrollExpectation.fulfill() }
        let cgEvent = try XCTUnwrap(
            CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: 12,
                wheel2: 0,
                wheel3: 0
            )
        )
        let screenPoint = window.convertPoint(toScreen: previewCenter)
        let primaryScreen = try XCTUnwrap(NSScreen.screens.first)
        cgEvent.location = CGPoint(
            x: screenPoint.x,
            y: primaryScreen.frame.maxY - screenPoint.y
        )
        let unscopedEvent = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        let windowScopedEvent = try XCTUnwrap(
            unscopedEvent.perform(
                NSSelectorFromString("_eventRelativeToWindow:"),
                with: window
            )?.takeUnretainedValue() as? NSEvent
        )
        XCTAssertTrue(windowScopedEvent.window === window)
        XCTAssertLessThan(distance(from: windowScopedEvent.locationInWindow, to: previewCenter), 1)

        NSApp.sendEvent(windowScopedEvent)
        XCTAssertEqual(XCTWaiter.wait(for: [scrollExpectation], timeout: 1), .completed)

        XCTAssertEqual(scrollProbe.scrollEventCount, 1)
        XCTAssertTrue(window.firstResponder === firstResponderBefore)
        XCTAssertEqual(controller.focusedPaneId, focusedPaneBefore)
        XCTAssertEqual(controller.keyboardFocusedPaneId, keyboardFocusedPaneBefore)
        XCTAssertEqual(controller.focusedPaneId, terminalPane)
        XCTAssertEqual(controller.keyboardFocusedPaneId, terminalPane)
        XCTAssertNotEqual(controller.focusedPaneId, previewPane)
        XCTAssertTrue(focusRequests.isEmpty)
    }

    @MainActor
    func testHandledLocalSamePaneTabStripDropReportsInsertAndClearsStateWithoutReordering() {
        let controller = BonsplitController()
        let pane = controller.internalController.rootNode.allPanes.first!
        let first = pane.tabs[0]
        let second = TabItem(title: "Second")
        pane.addTab(second)
        controller.internalController.draggingTab = first
        controller.internalController.dragSourcePaneId = pane.id
        var targetIndex: Int? = 2
        var lifecycle = TabDropLifecycle.hovering
        var request: BonsplitController.LocalTabDropRequest?
        controller.onLocalTabDrop = {
            request = $0
            return true
        }
        let delegate = TabDropDelegate(
            targetIndex: 2,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performLocalDrop(draggedTab: first, sourcePaneId: pane.id))

        XCTAssertEqual(request?.tabId, TabID(id: first.id))
        XCTAssertEqual(request?.sourcePaneId, pane.id)
        assertInsertDestination(request?.destination, targetPane: pane.id, targetIndex: 2)
        XCTAssertEqual(pane.tabs.map(\.id), [first.id, second.id])
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testHandledLocalCrossPaneTabStripDropReportsInsertAndSuppressesDefaultMove() {
        let controller = BonsplitController()
        let sourcePane = controller.internalController.rootNode.allPanes.first!
        let dragged = sourcePane.tabs[0]
        guard let targetPaneId = controller.splitPane(sourcePane.id, orientation: .horizontal) else {
            return XCTFail("Expected split pane")
        }
        let targetPane = controller.internalController.rootNode.findPane(targetPaneId)!
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = sourcePane.id
        var targetIndex: Int? = 0
        var lifecycle = TabDropLifecycle.hovering
        var request: BonsplitController.LocalTabDropRequest?
        controller.onLocalTabDrop = {
            request = $0
            return true
        }
        let delegate = TabDropDelegate(
            targetIndex: 0,
            pane: targetPane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: sourcePane.id))

        XCTAssertEqual(request?.tabId, TabID(id: dragged.id))
        XCTAssertEqual(request?.sourcePaneId, sourcePane.id)
        assertInsertDestination(request?.destination, targetPane: targetPane.id, targetIndex: 0)
        XCTAssertEqual(sourcePane.tabs.map(\.id), [dragged.id])
        XCTAssertTrue(targetPane.tabs.isEmpty)
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testHandledLocalPaneCenterDropReportsInsertNilAndSuppressesDefaultMove() {
        let controller = BonsplitController()
        let sourcePane = controller.internalController.rootNode.allPanes.first!
        let dragged = sourcePane.tabs[0]
        guard let targetPaneId = controller.splitPane(sourcePane.id, orientation: .horizontal) else {
            return XCTFail("Expected split pane")
        }
        let targetPane = controller.internalController.rootNode.findPane(targetPaneId)!
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = sourcePane.id
        var activeZone: DropZone? = .center
        var lifecycle = PaneDropLifecycle.hovering
        var request: BonsplitController.LocalTabDropRequest?
        controller.onLocalTabDrop = {
            request = $0
            return true
        }
        let delegate = UnifiedPaneDropDelegate(
            size: CGSize(width: 400, height: 300),
            pane: targetPane,
            controller: controller.internalController,
            bonsplitController: controller,
            activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: sourcePane.id, zone: .center))

        XCTAssertEqual(request?.tabId, TabID(id: dragged.id))
        assertInsertDestination(request?.destination, targetPane: targetPane.id, targetIndex: nil)
        XCTAssertEqual(sourcePane.tabs.map(\.id), [dragged.id])
        XCTAssertTrue(targetPane.tabs.isEmpty)
        XCTAssertNil(activeZone)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
    }

    @MainActor
    func testHandledLocalPaneEdgeDropsMapToLocalSplitEdges() {
        let zonesAndEdges: [(DropZone, BonsplitController.LocalTabDropEdge)] = [
            (.left, .left),
            (.right, .right),
            (.top, .up),
            (.bottom, .down)
        ]

        for (zone, edge) in zonesAndEdges {
            let controller = BonsplitController()
            let pane = controller.internalController.rootNode.allPanes.first!
            let dragged = pane.tabs[0]
            controller.internalController.activeDragTab = dragged
            controller.internalController.activeDragSourcePaneId = pane.id
            var activeZone: DropZone? = zone
            var lifecycle = PaneDropLifecycle.hovering
            var request: BonsplitController.LocalTabDropRequest?
            controller.onLocalTabDrop = {
                request = $0
                return true
            }
            let delegate = UnifiedPaneDropDelegate(
                size: CGSize(width: 400, height: 300),
                pane: pane,
                controller: controller.internalController,
                bonsplitController: controller,
                activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
                dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
            )

            XCTAssertTrue(delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: pane.id, zone: zone))

            assertSplitDestination(request?.destination, targetPane: pane.id, edge: edge)
            XCTAssertEqual(controller.internalController.rootNode.allPaneIds, [pane.id])
            XCTAssertNil(activeZone)
            XCTAssertEqual(lifecycle, .idle)
        }
    }

    @MainActor
    func testUnhandledLocalTabStripDropPreservesConfiguredFallbackMove() {
        let controller = BonsplitController()
        let pane = controller.internalController.rootNode.allPanes.first!
        let first = pane.tabs[0]
        let second = TabItem(title: "Second")
        pane.addTab(second)
        var targetIndex: Int? = 2
        var lifecycle = TabDropLifecycle.hovering
        controller.onLocalTabDrop = { _ in false }
        let delegate = TabDropDelegate(
            targetIndex: 2,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performLocalDrop(draggedTab: first, sourcePaneId: pane.id))

        XCTAssertEqual(pane.tabs.map(\.id), [second.id, first.id])
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testRejectedLocalTabStripFallbackClearsDragStateWhenReorderingIsDisabled() {
        let configuration = BonsplitConfiguration(allowTabReordering: false)
        let controller = BonsplitController(configuration: configuration)
        let pane = controller.internalController.rootNode.allPanes.first!
        let first = pane.tabs[0]
        let second = TabItem(title: "Second")
        pane.addTab(second)
        controller.internalController.draggingTab = first
        controller.internalController.dragSourcePaneId = pane.id
        controller.internalController.activeDragTab = first
        controller.internalController.activeDragSourcePaneId = pane.id
        var targetIndex: Int? = 2
        var lifecycle = TabDropLifecycle.hovering
        controller.onLocalTabDrop = { _ in false }
        let delegate = TabDropDelegate(
            targetIndex: 2,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.performLocalDrop(draggedTab: first, sourcePaneId: pane.id))

        XCTAssertEqual(pane.tabs.map(\.id), [first.id, second.id])
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testRejectedCrossPaneTabStripFallbackClearsDragStateWhenCrossPaneMoveIsDisabled() {
        let configuration = BonsplitConfiguration(allowCrossPaneTabMove: false)
        let controller = BonsplitController(configuration: configuration)
        let sourcePane = controller.internalController.rootNode.allPanes.first!
        let dragged = sourcePane.tabs[0]
        guard let targetPaneId = controller.splitPane(sourcePane.id, orientation: .horizontal) else {
            return XCTFail("Expected split pane")
        }
        let targetPane = controller.internalController.rootNode.findPane(targetPaneId)!
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = sourcePane.id
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = sourcePane.id
        var targetIndex: Int? = 0
        var lifecycle = TabDropLifecycle.hovering
        controller.onLocalTabDrop = { _ in false }
        let delegate = TabDropDelegate(
            targetIndex: 0,
            pane: targetPane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: sourcePane.id))

        XCTAssertEqual(sourcePane.tabs.map(\.id), [dragged.id])
        XCTAssertTrue(targetPane.tabs.isEmpty)
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testInactiveTabStripRejectsLocalDropBeforeDispatch() {
        let controller = BonsplitController()
        controller.isInteractive = false
        let pane = controller.internalController.rootNode.allPanes.first!
        let dragged = pane.tabs[0]
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = pane.id
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = pane.id
        let tabIDs = controller.allTabIds
        let paneIDs = controller.allPaneIds
        var targetIndex: Int? = 0
        var lifecycle = TabDropLifecycle.hovering
        var dispatched = false
        controller.onLocalTabDrop = { _ in
            dispatched = true
            return true
        }
        let delegate = TabDropDelegate(
            targetIndex: 0,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(
            delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: pane.id)
        )

        XCTAssertFalse(dispatched)
        XCTAssertEqual(controller.allTabIds, tabIDs)
        XCTAssertEqual(controller.allPaneIds, paneIDs)
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testInactiveTabStripValidationRejectionClearsDropState() {
        let controller = BonsplitController()
        controller.isInteractive = false
        let pane = controller.internalController.rootNode.allPanes.first!
        let dragged = pane.tabs[0]
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = pane.id
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = pane.id
        var targetIndex: Int? = 0
        var lifecycle = TabDropLifecycle.hovering
        var dispatched = false
        controller.onLocalTabDrop = { _ in
            dispatched = true
            return true
        }
        let delegate = TabDropDelegate(
            targetIndex: 0,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.rejectInactiveDrop())

        XCTAssertFalse(dispatched)
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testUnhandledLocalPaneCenterDropPreservesConfiguredFallbackMove() {
        let controller = BonsplitController()
        let sourcePane = controller.internalController.rootNode.allPanes.first!
        let dragged = sourcePane.tabs[0]
        guard let targetPaneId = controller.splitPane(sourcePane.id, orientation: .horizontal) else {
            return XCTFail("Expected split pane")
        }
        let targetPane = controller.internalController.rootNode.findPane(targetPaneId)!
        var activeZone: DropZone? = .center
        var lifecycle = PaneDropLifecycle.hovering
        controller.onLocalTabDrop = { _ in false }
        let delegate = UnifiedPaneDropDelegate(
            size: CGSize(width: 400, height: 300),
            pane: targetPane,
            controller: controller.internalController,
            bonsplitController: controller,
            activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: sourcePane.id, zone: .center))

        XCTAssertTrue(sourcePane.tabs.isEmpty)
        XCTAssertEqual(targetPane.tabs.map(\.id), [dragged.id])
        XCTAssertNil(activeZone)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testInactivePaneSurfaceRejectsLocalDropBeforeDispatch() {
        let controller = BonsplitController()
        controller.isInteractive = false
        let pane = controller.internalController.rootNode.allPanes.first!
        let dragged = pane.tabs[0]
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = pane.id
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = pane.id
        let tabIDs = controller.allTabIds
        let paneIDs = controller.allPaneIds
        var activeZone: DropZone? = .center
        var lifecycle = PaneDropLifecycle.hovering
        var dispatched = false
        controller.onLocalTabDrop = { _ in
            dispatched = true
            return true
        }
        let delegate = UnifiedPaneDropDelegate(
            size: CGSize(width: 400, height: 300),
            pane: pane,
            controller: controller.internalController,
            bonsplitController: controller,
            activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(
            delegate.performLocalDrop(draggedTab: dragged, sourcePaneId: pane.id, zone: .center)
        )

        XCTAssertFalse(dispatched)
        XCTAssertEqual(controller.allTabIds, tabIDs)
        XCTAssertEqual(controller.allPaneIds, paneIDs)
        XCTAssertNil(activeZone)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testInactivePaneSurfaceValidationRejectionClearsDropState() {
        let controller = BonsplitController()
        controller.isInteractive = false
        let pane = controller.internalController.rootNode.allPanes.first!
        let dragged = pane.tabs[0]
        controller.internalController.draggingTab = dragged
        controller.internalController.dragSourcePaneId = pane.id
        controller.internalController.activeDragTab = dragged
        controller.internalController.activeDragSourcePaneId = pane.id
        var activeZone: DropZone? = .center
        var lifecycle = PaneDropLifecycle.hovering
        var dispatched = false
        controller.onLocalTabDrop = { _ in
            dispatched = true
            return true
        }
        let delegate = UnifiedPaneDropDelegate(
            size: CGSize(width: 400, height: 300),
            pane: pane,
            controller: controller.internalController,
            bonsplitController: controller,
            activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.rejectInactiveDrop())

        XCTAssertFalse(dispatched)
        XCTAssertNil(activeZone)
        XCTAssertEqual(lifecycle, .idle)
        XCTAssertNil(controller.internalController.draggingTab)
        XCTAssertNil(controller.internalController.dragSourcePaneId)
        XCTAssertNil(controller.internalController.activeDragTab)
        XCTAssertNil(controller.internalController.activeDragSourcePaneId)
    }

    @MainActor
    func testExternalTransferDropUsesExternalHookOnly() {
        let controller = BonsplitController()
        let pane = controller.internalController.rootNode.allPanes.first!
        let tab = TabItem(title: "External")
        let sourcePaneId = PaneID()
        let transfer = TabTransferData(tab: tab, sourcePaneId: sourcePaneId.id)
        var localHookCalled = false
        var externalRequest: BonsplitController.ExternalTabDropRequest?
        controller.onLocalTabDrop = { _ in
            localHookCalled = true
            return true
        }
        controller.onExternalTabDrop = {
            externalRequest = $0
            return true
        }
        var targetIndex: Int? = 1
        var lifecycle = TabDropLifecycle.hovering
        let delegate = TabDropDelegate(
            targetIndex: 1,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertTrue(delegate.performExternalDrop(transfer: transfer))

        XCTAssertFalse(localHookCalled)
        XCTAssertEqual(externalRequest?.tabId, TabID(id: tab.id))
        XCTAssertEqual(externalRequest?.sourcePaneId, sourcePaneId)
        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testRejectedExternalTabStripDropClearsDropIndicator() {
        let controller = BonsplitController()
        let pane = controller.internalController.rootNode.allPanes.first!
        let tab = TabItem(title: "External")
        let transfer = TabTransferData(tab: tab, sourcePaneId: PaneID().id)
        controller.onExternalTabDrop = { _ in false }
        var targetIndex: Int? = 1
        var lifecycle = TabDropLifecycle.hovering
        let delegate = TabDropDelegate(
            targetIndex: 1,
            pane: pane,
            bonsplitController: controller,
            controller: controller.internalController,
            dropTargetIndex: Binding(get: { targetIndex }, set: { targetIndex = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.performExternalDrop(transfer: transfer))

        XCTAssertNil(targetIndex)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testRejectedExternalPaneSurfaceDropClearsDropIndicator() {
        let controller = BonsplitController()
        let pane = controller.internalController.rootNode.allPanes.first!
        let tab = TabItem(title: "External")
        let transfer = TabTransferData(tab: tab, sourcePaneId: PaneID().id)
        controller.onExternalTabDrop = { _ in false }
        var activeZone: DropZone? = .center
        var lifecycle = PaneDropLifecycle.hovering
        let delegate = UnifiedPaneDropDelegate(
            size: CGSize(width: 400, height: 300),
            pane: pane,
            controller: controller.internalController,
            bonsplitController: controller,
            activeDropZone: Binding(get: { activeZone }, set: { activeZone = $0 }),
            dropLifecycle: Binding(get: { lifecycle }, set: { lifecycle = $0 })
        )

        XCTAssertFalse(delegate.performExternalDrop(transfer: transfer, zone: .center))

        XCTAssertNil(activeZone)
        XCTAssertEqual(lifecycle, .idle)
    }

    @MainActor
    func testTranslucentSplitWrappersStayClear() {
        let appearance = BonsplitConfiguration.Appearance(
            enableAnimations: false,
            chromeColors: .init(backgroundHex: "#11223380")
        )
        let configuration = BonsplitConfiguration(appearance: appearance)
        let controller = BonsplitController(configuration: configuration)
        _ = controller.createTab(title: "Base")
        guard let sourcePane = controller.focusedPaneId else {
            XCTFail("Expected focused pane")
            return
        }
        guard controller.splitPane(sourcePane, orientation: .horizontal) != nil else {
            XCTFail("Expected splitPane to create a new pane")
            return
        }

        let hostingView = NSHostingView(
            rootView: BonsplitView(controller: controller) { _, _ in
                Color.clear
            } emptyPane: { _ in
                Color.clear
            }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        guard let contentView = window.contentView else {
            XCTFail("Expected content view")
            return
        }

        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)

        window.makeKeyAndOrderFront(nil)
        contentView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        guard let splitView = firstDescendant(ofType: NSSplitView.self, in: hostingView) else {
            XCTFail("Expected split view")
            return
        }
        XCTAssertEqual(splitView.arrangedSubviews.count, 2)

        let dividerBackground = splitView.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
        XCTAssertNotNil(dividerBackground, "Expected split view to be layer-backed")
        XCTAssertEqual(
            dividerBackground?.alphaComponent ?? 0,
            0,
            accuracy: 0.001,
            "Split root should stay clear so translucent pane chrome is painted only once"
        )

        for container in splitView.arrangedSubviews {
            let background = container.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
            XCTAssertNotNil(background, "Expected arranged subview to be layer-backed")
            XCTAssertEqual(
                background?.alphaComponent ?? -1,
                0,
                accuracy: 0.001,
                "Split-only wrapper containers should stay clear so translucent pane chrome is not composited twice"
            )
        }
    }

    @MainActor
    func testSplitContentAlphaMatchesSinglePane() {
        let appearance = BonsplitConfiguration.Appearance(
            enableAnimations: false,
            chromeColors: .init(backgroundHex: "#11223380")
        )
        let expectedAlpha = CGFloat(128.0 / 255.0)
        let samplePoint = NSPoint(x: 100, y: 100)

        let singlePaneController = BonsplitController(
            configuration: BonsplitConfiguration(appearance: appearance)
        )
        _ = singlePaneController.createTab(title: "Base")

        guard let singlePaneAlpha = renderedAlpha(
            for: singlePaneController,
            samplePoint: samplePoint
        ) else {
            XCTFail("Expected single-pane rendered alpha")
            return
        }
        XCTAssertEqual(
            singlePaneAlpha,
            expectedAlpha,
            accuracy: 0.03,
            "Single-pane content should preserve the configured translucent alpha"
        )

        let splitController = BonsplitController(
            configuration: BonsplitConfiguration(appearance: appearance)
        )
        _ = splitController.createTab(title: "Base")
        guard let sourcePane = splitController.focusedPaneId else {
            XCTFail("Expected focused pane")
            return
        }
        guard splitController.splitPane(sourcePane, orientation: .horizontal) != nil else {
            XCTFail("Expected splitPane to create a new pane")
            return
        }

        guard let splitAlpha = renderedAlpha(
            for: splitController,
            samplePoint: samplePoint
        ) else {
            XCTFail("Expected split rendered alpha")
            return
        }

        XCTAssertEqual(
            splitAlpha,
            singlePaneAlpha,
            accuracy: 0.03,
            "Split mode should render the same content alpha as single-pane mode"
        )
    }

    private func withShortcutHintDefaultsSuite(_ body: (UserDefaults) -> Void) {
        let suiteName = "BonsplitShortcutHintPolicyTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create defaults suite")
            return
        }

        defaults.removePersistentDomain(forName: suiteName)
        body(defaults)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func shortcutData(
        key: String,
        command: Bool,
        shift: Bool,
        option: Bool,
        control: Bool
    ) -> Data {
        let payload: [String: Any] = [
            "key": key,
            "command": command,
            "shift": shift,
            "option": option,
            "control": control
        ]
        return try! JSONSerialization.data(withJSONObject: payload, options: [])
    }

    private func firstDescendant<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T {
            return match
        }
        for subview in root.subviews {
            if let match = firstDescendant(ofType: type, in: subview) {
                return match
            }
        }
        return nil
    }

    private func paneInteractionFocusViews(in root: NSView) -> [NSView] {
        var matches: [NSView] = []
        collectPaneInteractionFocusViews(in: root, into: &matches)
        return matches
    }

    private func collectPaneInteractionFocusViews(in root: NSView, into matches: inout [NSView]) {
        if String(describing: type(of: root)).contains("PaneInteractionFocusView") {
            matches.append(root)
        }
        for subview in root.subviews {
            collectPaneInteractionFocusViews(in: subview, into: &matches)
        }
    }

    private func distance(from lhs: NSPoint, to rhs: NSPoint) -> CGFloat {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    @MainActor
    private func renderedAlpha(
        for controller: BonsplitController,
        samplePoint: NSPoint,
        size: NSSize = NSSize(width: 800, height: 600)
    ) -> CGFloat? {
        let hostingView = NSHostingView(
            rootView: BonsplitView(controller: controller) { _, _ in
                Color.clear
            } emptyPane: { _ in
                Color.clear
            }
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        defer { window.orderOut(nil) }
        guard let contentView = window.contentView else { return nil }

        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.frame = contentView.bounds
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)

        window.makeKeyAndOrderFront(nil)
        contentView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        contentView.layoutSubtreeIfNeeded()

        return renderedColor(in: hostingView, at: samplePoint)?.alphaComponent
    }

    private func assertInsertDestination(
        _ destination: BonsplitController.LocalTabDropRequest.Destination?,
        targetPane: PaneID,
        targetIndex: Int?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .insert(let actualPane, let actualIndex) = destination else {
            XCTFail("Expected insert destination", file: file, line: line)
            return
        }
        XCTAssertEqual(actualPane, targetPane, file: file, line: line)
        XCTAssertEqual(actualIndex, targetIndex, file: file, line: line)
    }

    private func assertSplitDestination(
        _ destination: BonsplitController.LocalTabDropRequest.Destination?,
        targetPane: PaneID,
        edge: BonsplitController.LocalTabDropEdge,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .split(let actualPane, let actualEdge) = destination else {
            XCTFail("Expected split destination", file: file, line: line)
            return
        }
        XCTAssertEqual(actualPane, targetPane, file: file, line: line)
        XCTAssertEqual(actualEdge, edge, file: file, line: line)
    }

    @MainActor
    private func renderedColor(in view: NSView, at point: NSPoint) -> NSColor? {
        let integralBounds = view.bounds.integral
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: integralBounds) else { return nil }
        bitmap.size = integralBounds.size
        view.cacheDisplay(in: integralBounds, to: bitmap)

        let x = Int(point.x.rounded())
        let y = Int(point.y.rounded())
        guard x >= 0,
              y >= 0,
              x < bitmap.pixelsWide,
              y < bitmap.pixelsHigh else { return nil }
        return bitmap.colorAt(x: x, y: y)
    }

    @MainActor
    private func makeLeftMouseDownEvent(
        in view: NSView,
        at point: NSPoint,
        clickCount: Int
    ) throws -> NSEvent {
        guard let window = view.window else {
            throw NSError(domain: "BonsplitTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing window"])
        }
        let pointInWindow = view.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: pointInWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        ) else {
            throw NSError(domain: "BonsplitTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create mouse event"])
        }
        return event
    }
}

private extension NSRect {
    var center: NSPoint {
        NSPoint(x: midX, y: midY)
    }
}
