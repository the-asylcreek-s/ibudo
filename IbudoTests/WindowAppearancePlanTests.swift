import AppKit
import XCTest
@testable import Ibudo

@MainActor
final class WindowAppearancePlanTests: XCTestCase {
    func testDefaultPlanIsLiquidGlassReadyWithoutPrivateBlur() {
        let plan = WindowAppearancePlan.default

        XCTAssertEqual(plan.title, "Ibudo")
        XCTAssertFalse(plan.isOpaque)
        XCTAssertTrue(plan.prefersLiquidGlass)
        XCTAssertFalse(plan.usesPrivateCompositorBlur)
        XCTAssertEqual(plan.backgroundColor, NSColor.clear)
    }

    func testPlanKeepsFutureBlurIsolated() {
        let plan = WindowAppearancePlan(
            title: "Ibudo",
            isOpaque: false,
            backgroundColor: .clear,
            prefersLiquidGlass: true,
            usesPrivateCompositorBlur: true
        )

        XCTAssertTrue(plan.usesPrivateCompositorBlur)
    }
}
