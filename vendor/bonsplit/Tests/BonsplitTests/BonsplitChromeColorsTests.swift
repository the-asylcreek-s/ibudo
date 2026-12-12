import AppKit
@testable import Bonsplit
import XCTest

final class BonsplitChromeColorsTests: XCTestCase {
    func testPaneBackgroundCanBeTransparentIndependently() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(
                backgroundHex: "#1122337F",
                tabBarBackgroundHex: "#4455667F",
                splitButtonBackdropHex: "#7788997F",
                paneBackgroundHex: "#00000000",
                borderHex: "#AABBCC55"
            )
        )

        XCTAssertEqual(
            TabBarColors.nsColorPaneBackground(for: appearance).hexString(includeAlpha: true),
            "#00000000"
        )
        XCTAssertEqual(
            TabBarColors.nsColorBarBackground(for: appearance).hexString(includeAlpha: true),
            "#4455667F"
        )
        XCTAssertEqual(
            TabBarColors.nsColorSplitButtonBackdrop(for: appearance).hexString(includeAlpha: true),
            "#7788997F"
        )
    }

    func testRoleColorsFallbackToSemanticBackground() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(backgroundHex: "#1122337F")
        )

        XCTAssertEqual(
            TabBarColors.nsColorPaneBackground(for: appearance).hexString(includeAlpha: true),
            "#1122337F"
        )
        XCTAssertEqual(
            TabBarColors.nsColorBarBackground(for: appearance).hexString(includeAlpha: true),
            "#1122337F"
        )
        XCTAssertEqual(
            TabBarColors.nsColorSplitButtonBackdrop(for: appearance).hexString(includeAlpha: true),
            "#1122337F"
        )
    }

    func testSplitButtonBackdropFallsBackToTabBarBackgroundBeforeSemanticBackground() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(tabBarBackgroundHex: "#4455667F")
        )

        XCTAssertEqual(
            TabBarColors.nsColorSplitButtonBackdrop(for: appearance).hexString(includeAlpha: true),
            "#4455667F"
        )
    }

    func testForegroundHexSetsTextColorRegardlessOfBackgroundLuminance() {
        for background in ["#FFFFFF", "#000000"] {
            let appearance = BonsplitConfiguration.Appearance(
                chromeColors: .init(backgroundHex: background, foregroundHex: "#336699")
            )
            let active = TabBarColors.nsColorActiveText(for: appearance).hexString(includeAlpha: false)
            let inactive = TabBarColors.nsColorInactiveText(for: appearance).hexString(includeAlpha: false)

            XCTAssertEqual(active, "#336699")
            XCTAssertEqual(inactive, "#336699")
        }
    }

    func testHighlightHexSetsDropIndicatorAndNotificationBadge() {
        let appearance = BonsplitConfiguration.Appearance(
            chromeColors: .init(highlightHex: "#FF8800")
        )

        XCTAssertEqual(
            NSColor(TabBarColors.dropIndicator(for: appearance)).hexString(includeAlpha: false),
            "#FF8800"
        )
        XCTAssertEqual(
            NSColor(TabBarColors.notificationBadge(for: appearance)).hexString(includeAlpha: false),
            "#FF8800"
        )
    }

    func testStatusTonesUseChromeColorsAndFallBackToSystemColors() {
        let themed = BonsplitConfiguration.Appearance(
            chromeColors: .init(highlightHex: "#112233", warningHex: "#FF8800", errorHex: "#EE1122",
                successHex: "#22AA44")
        )
        let plain = BonsplitConfiguration.Appearance()

        func hex(_ tone: TabStatusTone, _ appearance: BonsplitConfiguration.Appearance) -> String {
            NSColor(TabBarColors.statusTone(tone, for: appearance)).hexString(includeAlpha: false)
        }

        XCTAssertEqual(hex(.accent, themed), "#112233")
        XCTAssertEqual(hex(.warning, themed), "#FF8800")
        XCTAssertEqual(hex(.error, themed), "#EE1122")
        XCTAssertEqual(hex(.success, themed), "#22AA44")
        XCTAssertEqual(hex(.success, plain), NSColor.systemGreen.hexString(includeAlpha: false))
        XCTAssertEqual(hex(.warning, plain), NSColor.systemOrange.hexString(includeAlpha: false))
        XCTAssertEqual(hex(.error, plain), NSColor.systemRed.hexString(includeAlpha: false))
    }

    func testAppearanceStoresSharedBackdropFlag() {
        let appearance = BonsplitConfiguration.Appearance(usesSharedBackdrop: true)

        XCTAssertTrue(appearance.usesSharedBackdrop)
    }

    func testSoloPaneBlendDefaultsToOff() {
        XCTAssertFalse(BonsplitConfiguration.Appearance().soloPaneBlendsWithContent)
        XCTAssertFalse(BonsplitConfiguration.Appearance.default.soloPaneBlendsWithContent)
    }
}

private extension NSColor {
    func hexString(includeAlpha: Bool) -> String {
        let color = usingColorSpace(.sRGB) ?? self
        let red = Int(round(color.redComponent * 255))
        let green = Int(round(color.greenComponent * 255))
        let blue = Int(round(color.blueComponent * 255))
        let alpha = Int(round(color.alphaComponent * 255))

        if includeAlpha {
            return String(format: "#%02X%02X%02X%02X", red, green, blue, alpha)
        }

        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}
