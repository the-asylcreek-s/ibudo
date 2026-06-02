import XCTest
@testable import Ibudo

final class AppChromeDescriptorTests: XCTestCase {
    func testShellRegionsKeepAppShellOrder() {
        XCTAssertEqual(
            ShellRegionDescriptor.defaultRegions.map(\.id),
            [
                .workspaceSidebar,
                .contextHeader,
                .workspaceTabStrip,
                .paneCanvas,
                .rightSidebar,
                .composerDrawer,
                .statusBar,
            ]
        )
    }

    func testRightSidebarModesKeepStableOrderAndDefault() {
        XCTAssertEqual(RightSidebarModeDescriptor.defaultMode.id, .files)
        XCTAssertEqual(
            RightSidebarModeDescriptor.defaultModes.map(\.id),
            [.files, .git, .snippets, .ports, .activity, .ssh]
        )
        XCTAssertEqual(
            RightSidebarModeDescriptor.defaultModes.map(\.label),
            ["Files", "Git", "Snippets", "Ports", "Activity", "SSH"]
        )
    }

    func testRightSidebarModesDeclareContextStrategies() {
        let strategies = Dictionary(
            uniqueKeysWithValues: RightSidebarModeDescriptor.defaultModes.map { ($0.id, $0.contextStrategy) }
        )

        XCTAssertEqual(strategies[.files], .terminalLike)
        XCTAssertEqual(strategies[.git], .terminalLike)
        XCTAssertEqual(strategies[.snippets], .appGlobal)
        XCTAssertEqual(strategies[.ports], .localMachine)
        XCTAssertEqual(strategies[.activity], .workspace)
        XCTAssertEqual(strategies[.ssh], .appGlobal)
    }

    func testRightSidebarWidthBoundsAreDesktopSized() {
        let files = RightSidebarModeDescriptor.defaultMode

        XCTAssertEqual(files.minimumWidth, 240)
        XCTAssertEqual(files.defaultWidth, 300)
        XCTAssertEqual(files.maximumWidth, 380)
        XCTAssertLessThanOrEqual(files.minimumWidth, files.defaultWidth)
        XCTAssertLessThanOrEqual(files.defaultWidth, files.maximumWidth)
    }

    func testComposerEmptyStateDisablesSendWithoutTerminalTarget() {
        let state = ComposerEmptyState.noTerminalTarget

        XCTAssertEqual(state.targetLabel, "No terminal target")
        XCTAssertEqual(state.detail, "Focus a terminal or SSH pane to enable send.")
        XCTAssertFalse(state.canSend)
    }
}
