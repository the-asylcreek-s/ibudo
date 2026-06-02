import AppKit
import XCTest
@testable import Ibudo

final class IbudoThemeTests: XCTestCase {
    func testGruvboxThemeTokensMatchAcceptedBaseline() {
        XCTAssertEqual(IbudoTheme.name, "Gruvbox")
        XCTAssertEqual(IbudoTheme.accentHex, "#458588")
        XCTAssertEqual(IbudoTheme.backgroundHex, "#282828")
        XCTAssertEqual(IbudoTheme.foregroundHex, "#EBDBB2")
        XCTAssertEqual(IbudoTheme.uiFontName, "Maple Mono")
        XCTAssertEqual(IbudoTheme.codeFontName, "Maple Mono")
        XCTAssertTrue(IbudoTheme.translucentSidebarEnabled)
        XCTAssertEqual(IbudoTheme.contrastReference, 60)
        XCTAssertEqual(IbudoTheme.backgroundOpacity, 0.72)
        XCTAssertEqual(IbudoTheme.backgroundBlur, 20)
    }

    func testFontFallbackKeepsAppLaunchableWithoutMapleMono() {
        XCTAssertNotNil(IbudoTheme.uiFont(size: 14))
        XCTAssertNotNil(IbudoTheme.codeFont(size: 14))
    }
}
