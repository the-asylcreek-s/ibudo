import AppKit
@testable import Bonsplit
import XCTest

final class BonsplitTabFontTests: XCTestCase {
    func testUnsetFamilyUsesTheSystemFont() {
        let font = BonsplitConfiguration.Appearance(tabTitleFontSize: 15)
            .tabNSFont(size: 15, weight: .medium)

        XCTAssertEqual(font, NSFont.systemFont(ofSize: 15, weight: .medium))
    }

    func testMissingFamilyFallsBackToTheSystemFontNotAMonospacedOne() {
        let appearance = BonsplitConfiguration.Appearance(tabTitleFontName: "No Such Family 7d3c")

        XCTAssertEqual(appearance.tabNSFont(size: 11), NSFont.systemFont(ofSize: 11))
        XCTAssertFalse(appearance.tabNSFont(size: 11).isFixedPitch)
    }

    func testInstalledFamilyIsUsed() {
        let appearance = BonsplitConfiguration.Appearance(tabTitleFontName: "Menlo")

        XCTAssertEqual(appearance.tabNSFont(size: 11).familyName, "Menlo")
    }
}
