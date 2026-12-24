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

    func testItalicFaceAppliesToEveryWeight() {
        var appearance = BonsplitConfiguration.Appearance(tabTitleFontName: "Menlo")
        appearance.tabTitleFontStyle = "Italic"

        for weight in [NSFont.Weight.regular, .semibold] {
            let traits = appearance.tabNSFont(size: 11, weight: weight).fontDescriptor.symbolicTraits
            XCTAssertTrue(traits.contains(.italic))
            XCTAssertEqual(traits.contains(.bold), weight == .semibold)
        }
    }

    func testTabBarMetricsAreUnchangedAtScaleOneAndFollowIconScale() {
        var appearance = BonsplitConfiguration.Appearance()
        XCTAssertEqual(appearance.scaled(TabBarMetrics.tabHeight), 30)
        XCTAssertEqual(appearance.scaled(TabBarMetrics.tabMaxWidth), 220)

        appearance.iconScale = 20.0 / 13.0
        XCTAssertEqual(appearance.scaled(TabBarMetrics.tabHeight), 46, accuracy: 0.01)
        XCTAssertEqual(appearance.scaled(TabBarMetrics.tabMaxWidth), 338.5, accuracy: 0.01)
    }
}
