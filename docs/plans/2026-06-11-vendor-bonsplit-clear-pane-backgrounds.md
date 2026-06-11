# Vendor Bonsplit Clear Pane Backgrounds Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Vendor Bonsplit and configure Ibudo so Bonsplit pane slots do not paint over the shared window glass/opacity surface.

**Architecture:** Ibudo keeps owning the window backdrop through `WindowGlassBackground` and `WindowAppearanceController`. A vendored Bonsplit package gains separate chrome color roles so the pane canvas can be transparent while semantic tab text and border derivation still use the theme background. Ibudo then configures each `BonsplitWorkspaceTabSurface` with clear local pane, tab-bar, and split-button backdrops, and removes the placeholder pane fill that currently adds another translucent layer.

**Tech Stack:** macOS SwiftUI, AppKit, Xcode project Swift Package dependency, vendored SwiftPM package `Bonsplit`, XCTest.

---

## Files

- Create: `vendor/bonsplit/**`
  - Local SwiftPM package copied from `/Users/asyl/Documents/cmux/vendor/bonsplit`.
- Modify: `Ibudo.xcodeproj/project.pbxproj`
  - Switch the Bonsplit package reference from remote `https://github.com/almonk/bonsplit.git` to local `vendor/bonsplit`.
- Modify: `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
  - Let Xcode remove the remote Bonsplit pin after local package resolution.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitConfiguration.swift`
  - Add separate tab-bar, split-button, and pane background color roles plus shared-backdrop state.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Styling/TabBarColors.swift`
  - Resolve pane, tab-bar, and split-button colors independently.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
  - Use the role-specific tab-bar color helper where NSColor conversion is needed.
- Create: `vendor/bonsplit/Tests/BonsplitTests/BonsplitChromeColorsTests.swift`
  - Verify transparent pane backgrounds are honored independently of semantic chrome background.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  - Configure Bonsplit with the clear shared-backdrop appearance.
- Modify: `IbudoAppShell/AppChrome/PanePlaceholderContentView.swift`
  - Stop painting a full-pane placeholder background over the shared window glass.
- Modify: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
  - Verify Ibudo creates Bonsplit surfaces with clear local backdrops.

Do not commit during execution unless the user explicitly asks for a commit.

---

### Task 1: Vendor Bonsplit And Switch Xcode To The Local Package

**Files:**

- Create: `vendor/bonsplit/**`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Modify: `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`

- [ ] **Step 1: Copy the Bonsplit package into the repo**

Run:

```bash
mkdir -p vendor
rsync -a --exclude .git /Users/asyl/Documents/cmux/vendor/bonsplit/ vendor/bonsplit/
```

Expected:

```text
vendor/bonsplit/Package.swift
vendor/bonsplit/Sources/Bonsplit/Public/BonsplitConfiguration.swift
vendor/bonsplit/Tests/BonsplitTests
```

- [ ] **Step 2: Switch the Xcode package reference to local**

In `Ibudo.xcodeproj/project.pbxproj`, replace the Bonsplit package reference object:

```diff
-/* Begin XCRemoteSwiftPackageReference section */
+/* Begin XCLocalSwiftPackageReference section */
+		000000000000000000000302 /* XCLocalSwiftPackageReference "bonsplit" */ = {
+			isa = XCLocalSwiftPackageReference;
+			relativePath = vendor/bonsplit;
+		};
+/* End XCLocalSwiftPackageReference section */
+/* Begin XCRemoteSwiftPackageReference section */
		0000000000000000000000F9 /* XCRemoteSwiftPackageReference "GRDB.swift" */ = {
			isa = XCRemoteSwiftPackageReference;
			repositoryURL = "https://github.com/groue/GRDB.swift.git";
			requirement = {
				kind = upToNextMajorVersion;
				minimumVersion = 7.10.0;
			};
		};
-		000000000000000000000302 /* XCRemoteSwiftPackageReference "bonsplit" */ = {
-			isa = XCRemoteSwiftPackageReference;
-			repositoryURL = "https://github.com/almonk/bonsplit.git";
-			requirement = {
-				kind = upToNextMajorVersion;
-				minimumVersion = 1.1.1;
-			};
-		};
 /* End XCRemoteSwiftPackageReference section */
```

Keep the existing product dependency unchanged:

```text
000000000000000000000300 /* Bonsplit */ = {
	isa = XCSwiftPackageProductDependency;
	package = 000000000000000000000302 /* XCLocalSwiftPackageReference "bonsplit" */;
	productName = Bonsplit;
};
```

- [ ] **Step 3: Resolve packages**

Run:

```bash
xcodebuild -resolvePackageDependencies -project Ibudo.xcodeproj -scheme Ibudo
```

Expected: command exits `0`.

Then inspect `Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. Expected: the `bonsplit` remote pin is gone and the `grdb.swift` pin remains.

- [ ] **Step 4: Verify the app still builds against the vendored package**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: tests pass before behavior changes. If this fails because local package schemes were not refreshed, run package resolution once more and rerun the same command.

---

### Task 2: Add Role-Specific Bonsplit Chrome Colors

**Files:**

- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitConfiguration.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Styling/TabBarColors.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
- Create: `vendor/bonsplit/Tests/BonsplitTests/BonsplitChromeColorsTests.swift`

- [ ] **Step 1: Write the failing Bonsplit package tests**

Create `vendor/bonsplit/Tests/BonsplitTests/BonsplitChromeColorsTests.swift`:

```swift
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

    func testAppearanceStoresSharedBackdropFlag() {
        let appearance = BonsplitConfiguration.Appearance(usesSharedBackdrop: true)

        XCTAssertTrue(appearance.usesSharedBackdrop)
    }
}
```

- [ ] **Step 2: Run tests and confirm they fail for missing API**

Run:

```bash
swift test --package-path vendor/bonsplit --filter BonsplitChromeColorsTests
```

Expected: fail with missing `tabBarBackgroundHex`, `splitButtonBackdropHex`, `paneBackgroundHex`, `usesSharedBackdrop`, or helper symbols.

- [ ] **Step 3: Extend `ChromeColors` and `Appearance`**

In `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitConfiguration.swift`, replace `Appearance.ChromeColors` with:

```swift
        public struct ChromeColors: Sendable {
            public var backgroundHex: String?
            public var tabBarBackgroundHex: String?
            public var splitButtonBackdropHex: String?
            public var paneBackgroundHex: String?
            public var borderHex: String?

            public init(
                backgroundHex: String? = nil,
                tabBarBackgroundHex: String? = nil,
                splitButtonBackdropHex: String? = nil,
                paneBackgroundHex: String? = nil,
                borderHex: String? = nil
            ) {
                self.backgroundHex = backgroundHex
                self.tabBarBackgroundHex = tabBarBackgroundHex
                self.splitButtonBackdropHex = splitButtonBackdropHex
                self.paneBackgroundHex = paneBackgroundHex
                self.borderHex = borderHex
            }
        }
```

Add this stored property next to `public var chromeColors: ChromeColors`:

```swift
        public var usesSharedBackdrop: Bool
```

Update the `Appearance` initializer signature:

```swift
            enableAnimations: Bool = true,
            chromeColors: ChromeColors = .init(),
            usesSharedBackdrop: Bool = false
        ) {
```

Assign it inside the initializer:

```swift
            self.chromeColors = chromeColors
            self.usesSharedBackdrop = usesSharedBackdrop
```

- [ ] **Step 4: Add role-specific color resolution**

In `vendor/bonsplit/Sources/Bonsplit/Internal/Styling/TabBarColors.swift`, replace the private background helpers and public pane/bar background helpers with:

```swift
    private static func chromeColor(_ value: String?) -> NSColor? {
        guard let value else { return nil }
        return NSColor(bonsplitHex: value)
    }

    private static func chromeBackgroundColor(
        for appearance: BonsplitConfiguration.Appearance
    ) -> NSColor? {
        chromeColor(appearance.chromeColors.backgroundHex)
    }

    private static func chromeBorderColor(
        for appearance: BonsplitConfiguration.Appearance
    ) -> NSColor? {
        chromeColor(appearance.chromeColors.borderHex)
    }

    private static func effectiveBackgroundColor(
        _ roleColor: String?,
        for appearance: BonsplitConfiguration.Appearance,
        fallback fallbackColor: NSColor
    ) -> NSColor {
        chromeColor(roleColor)
            ?? chromeBackgroundColor(for: appearance)
            ?? fallbackColor
    }

    static func paneBackground(for appearance: BonsplitConfiguration.Appearance) -> Color {
        Color(nsColor: nsColorPaneBackground(for: appearance))
    }

    static func nsColorPaneBackground(for appearance: BonsplitConfiguration.Appearance) -> NSColor {
        effectiveBackgroundColor(
            appearance.chromeColors.paneBackgroundHex,
            for: appearance,
            fallback: .textBackgroundColor
        )
    }

    static var barBackground: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    static func barBackground(for appearance: BonsplitConfiguration.Appearance) -> Color {
        Color(nsColor: nsColorBarBackground(for: appearance))
    }

    static func nsColorBarBackground(for appearance: BonsplitConfiguration.Appearance) -> NSColor {
        effectiveBackgroundColor(
            appearance.chromeColors.tabBarBackgroundHex,
            for: appearance,
            fallback: .windowBackgroundColor
        )
    }

    static func splitButtonBackdrop(for appearance: BonsplitConfiguration.Appearance) -> Color {
        Color(nsColor: nsColorSplitButtonBackdrop(for: appearance))
    }

    static func nsColorSplitButtonBackdrop(for appearance: BonsplitConfiguration.Appearance) -> NSColor {
        effectiveBackgroundColor(
            appearance.chromeColors.splitButtonBackdropHex,
            for: appearance,
            fallback: nsColorBarBackground(for: appearance)
        )
    }
```

Keep existing text, active-tab, hover, separator, drop-indicator, dirty-indicator, and notification-badge logic intact.

- [ ] **Step 5: Use the NSColor helper in `TabBarView`**

In `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`, update the `buttonBackdropColor` cases that convert the bar background:

```diff
-            let c = NSColor(TabBarColors.barBackground(for: appearance))
+            let c = TabBarColors.nsColorBarBackground(for: appearance)
             return (c.usingColorSpace(.sRGB) ?? c).withAlphaComponent(1.0)
```

```diff
-            let chrome = NSColor(TabBarColors.barBackground(for: appearance))
+            let chrome = TabBarColors.nsColorBarBackground(for: appearance)
             let winBg = NSColor.windowBackgroundColor
```

- [ ] **Step 6: Run Bonsplit tests**

Run:

```bash
swift test --package-path vendor/bonsplit --filter BonsplitChromeColorsTests
```

Expected: the new tests pass.

Then run:

```bash
swift test --package-path vendor/bonsplit
```

Expected: the Bonsplit package test suite passes.

---

### Task 3: Configure Ibudo To Use Clear Local Bonsplit Backdrops

**Files:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

- [ ] **Step 1: Write the failing Ibudo surface test**

Add this test to `AppShellBonsplitLayoutAdapterTests` after `testInitialSurfaceCleansWelcomeTabAndMapsOnePane`:

```swift
  func testSurfaceUsesClearBonsplitLocalBackdrops() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let appearance = surface.controller.configuration.appearance

    XCTAssertTrue(appearance.usesSharedBackdrop)
    XCTAssertEqual(appearance.chromeColors.backgroundHex, IbudoTheme.backgroundHex)
    XCTAssertEqual(appearance.chromeColors.tabBarBackgroundHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.splitButtonBackdropHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.paneBackgroundHex, "#00000000")
  }
```

- [ ] **Step 2: Run the test and confirm it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests/testSurfaceUsesClearBonsplitLocalBackdrops
```

Expected: fail because the current surface uses `appearance: .default`.

- [ ] **Step 3: Add the Ibudo Bonsplit appearance**

In `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`, replace the existing `appearance: .default` in `configuration`:

```diff
-    appearance: .default
+    appearance: Self.clearSharedBackdropAppearance
```

Add this static property next to `configuration`:

```swift
  private static let clearSharedBackdropAppearance = BonsplitConfiguration.Appearance(
    tabBarHeight: 33,
    tabTitleFontSize: 11,
    animationDuration: 0.15,
    enableAnimations: true,
    chromeColors: .init(
      backgroundHex: IbudoTheme.backgroundHex,
      tabBarBackgroundHex: "#00000000",
      splitButtonBackdropHex: "#00000000",
      paneBackgroundHex: "#00000000",
      borderHex: IbudoTheme.foreground.opacity(0.10).hexString(includeAlpha: true)
    ),
    usesSharedBackdrop: true
  )
```

If `Color.hexString(includeAlpha:)` does not exist in Ibudo, use this AppKit-backed border color instead:

```swift
      borderHex: IbudoTheme.nsForeground.withAlphaComponent(0.10).hexString(includeAlpha: true)
```

Use the AppKit-backed version if the first compile attempt fails.

- [ ] **Step 4: Run the focused test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests/testSurfaceUsesClearBonsplitLocalBackdrops
```

Expected: the focused test passes.

---

### Task 4: Remove The Placeholder Pane Slot Fill

**Files:**

- Modify: `IbudoAppShell/AppChrome/PanePlaceholderContentView.swift`

- [ ] **Step 1: Replace the full-pane placeholder background**

In `PanePlaceholderContentView`, replace the final full-view background:

```diff
     .padding(12)
     .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
-    .background(AppChromeStyle.regionSunkenFill)
+    .background(Color.clear)
```

- [ ] **Step 2: Keep small foreground affordances unchanged**

Verify this small index badge remains unchanged:

```swift
          .background(AppChromeStyle.regionRaisedFill)
```

That badge is a local foreground affordance, not a pane-slot backdrop.

- [ ] **Step 3: Build the app shell tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: tests pass.

---

### Task 5: Verify Window Opacity Is Not Blocked By Pane Slots

**Files:**

- Test-only command verification against current source.

- [ ] **Step 1: Run focused appearance and Bonsplit tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/WindowGlassBackgroundTests -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests
```

Expected: tests pass.

- [ ] **Step 2: Run the full test suite if the focused tests pass**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

Expected: tests pass.

- [ ] **Step 3: Runtime visual verification**

Launch the app through Xcode or the existing project run path, then verify:

```text
1. Window background opacity is visibly controlled by WindowGlassBackground.
2. A single pane does not add an extra solid rectangle over the window glass.
3. Two split panes do not create darker duplicated translucent rectangles.
4. The Bonsplit tab strip remains readable.
5. Pane index badges and controls remain visible.
```

Observed failures map to these fixes:

```text
Pane rectangle still blocks opacity:
  check vendor/bonsplit/Sources/Bonsplit/Internal/Views/SplitViewContainer.swift uses TabBarColors.paneBackground(for: appearance)
  check Ibudo controller appearance has paneBackgroundHex "#00000000"

Tab strip disappears too much:
  set tabBarBackgroundHex to IbudoTheme.backgroundHex with alpha, keep paneBackgroundHex "#00000000"

Placeholder pane still looks double-tinted:
  re-check PanePlaceholderContentView final background is Color.clear
```

---

## Self-Review

Spec coverage:

- Vendor approach is covered by Task 1.
- Bonsplit clear pane-slot support is covered by Task 2.
- Ibudo mapping to cmux-style clear local backdrops is covered by Task 3.
- Ibudo placeholder fill removal is covered by Task 4.
- Unit and runtime verification are covered by Task 5.

Placeholder scan:

- The plan has no deferred implementation sections.
- Each code edit names the exact file and replacement.
- The only conditional branch is the `Color.hexString` compile fallback, with a concrete replacement.

Type consistency:

- `tabBarBackgroundHex`, `splitButtonBackdropHex`, `paneBackgroundHex`, and `usesSharedBackdrop` are introduced in Task 2 before Ibudo uses them in Task 3.
- `TabBarColors.nsColorBarBackground(for:)` is introduced before `TabBarView` uses it.
- `IbudoTheme.backgroundHex` and `IbudoTheme.nsForeground` already exist in `IbudoAppShell/Theme/IbudoTheme.swift`.
