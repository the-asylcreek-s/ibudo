# Ibudo App Shell 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the first native macOS Ibudo app skeleton with one launchable themed window, lifecycle logs, a Liquid Glass-ready AppKit window boundary, and focused tests.

**Architecture:** Create a minimal Xcode macOS app target plus one test target. Use SwiftUI for scene/root view composition, `@NSApplicationDelegateAdaptor` for lifecycle hooks, a static Gruvbox/Maple Mono theme baseline, and a small AppKit window accessor/controller for Liquid Glass-ready window behavior. Do not add panes, terminal runtime, storage, command registry, or fake product state.

**Tech Stack:** Swift, SwiftUI, AppKit, XCTest, OSLog, Xcode macOS app target.

---

## Source Layout

Create this structure:

```text
Ibudo.xcodeproj/
  project.pbxproj
Ibudo/
  AppDelegate.swift
  AppLifecycleLogger.swift
  Assets.xcassets/
    AppIcon.appiconset/
      Contents.json
    Contents.json
  IbudoApp.swift
  IbudoTheme.swift
  MainWindowView.swift
  WindowAccessor.swift
  WindowAppearanceController.swift
IbudoTests/
  AppLifecycleLoggerTests.swift
  IbudoThemeTests.swift
  WindowAppearancePlanTests.swift
```

Responsibilities:

| File | Responsibility |
| --- | --- |
| `Ibudo/IbudoApp.swift` | SwiftUI app entry point, main scene, default size, delegate installation. |
| `Ibudo/AppDelegate.swift` | AppKit lifecycle bridge and close/reopen logging. |
| `Ibudo/AppLifecycleLogger.swift` | Protocol-backed lifecycle event recording with OSLog and test recorder. |
| `Ibudo/IbudoTheme.swift` | Static Gruvbox/Maple Mono baseline for the first window. |
| `Ibudo/MainWindowView.swift` | Minimal native root view for the skeleton. |
| `Ibudo/WindowAccessor.swift` | SwiftUI-to-AppKit bridge that captures the hosting `NSWindow`. |
| `Ibudo/WindowAppearanceController.swift` | Applies default window policy and exposes future blur boundary. |
| `IbudoTests/AppLifecycleLoggerTests.swift` | Verifies lifecycle event ordering. |
| `IbudoTests/IbudoThemeTests.swift` | Verifies theme token values and font fallback names. |
| `IbudoTests/WindowAppearancePlanTests.swift` | Verifies Liquid Glass-ready default window policy. |

The Xcode project should have one app target named `Ibudo` and one test target named `IbudoTests`.

## Constraints

- Do not add repository commands to this plan or to execution notes.
- Do not add workspaces, panes, terminal runtime, storage, restore, command registry, settings, or keymaps.
- Do not implement private compositor blur in this task.
- Do not implement a theme picker, import flow, copy theme action, or persisted settings.
- Do not introduce global product state for future surfaces.
- Use build and runtime evidence before marking the task complete.

---

### Task 1: Create The Xcode App Skeleton

**Files:**

- Create: `Ibudo.xcodeproj/project.pbxproj`
- Create: `Ibudo/Assets.xcassets/Contents.json`
- Create: `Ibudo/Assets.xcassets/AppIcon.appiconset/Contents.json`

- [ ] **Step 1: Create the app and test target project**

Create `Ibudo.xcodeproj/project.pbxproj` as a minimal macOS Xcode project with:

- project name `Ibudo`
- app target `Ibudo`
- test target `IbudoTests`
- generated app and test Info.plist files
- macOS deployment target `26.0`
- Swift version `6.0`
- app bundle identifier `com.ibudo.app`
- test bundle identifier `com.ibudo.app.tests`
- app source files from `Ibudo/`
- test source files from `IbudoTests/`
- app resource folder `Ibudo/Assets.xcassets`

Use these target settings:

```text
Ibudo target:
  PRODUCT_NAME = Ibudo
  PRODUCT_BUNDLE_IDENTIFIER = com.ibudo.app
  GENERATE_INFOPLIST_FILE = YES
  INFOPLIST_KEY_CFBundleDisplayName = Ibudo
  INFOPLIST_KEY_LSApplicationCategoryType = public.app-category.developer-tools
  INFOPLIST_KEY_NSHumanReadableCopyright = ""
  MACOSX_DEPLOYMENT_TARGET = 26.0
  SWIFT_VERSION = 6.0
  ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon

IbudoTests target:
  PRODUCT_NAME = IbudoTests
  PRODUCT_BUNDLE_IDENTIFIER = com.ibudo.app.tests
  GENERATE_INFOPLIST_FILE = YES
  MACOSX_DEPLOYMENT_TARGET = 26.0
  SWIFT_VERSION = 6.0
  TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Ibudo.app/Contents/MacOS/Ibudo"
  BUNDLE_LOADER = "$(TEST_HOST)"
```

- [ ] **Step 2: Add minimal asset catalog metadata**

Create `Ibudo/Assets.xcassets/Contents.json`:

```json
{
  "info": {
    "author": "xcode",
    "version": 1
  }
}
```

Create `Ibudo/Assets.xcassets/AppIcon.appiconset/Contents.json`:

```json
{
  "images": [
    {
      "idiom": "mac",
      "scale": "1x",
      "size": "16x16"
    },
    {
      "idiom": "mac",
      "scale": "2x",
      "size": "16x16"
    },
    {
      "idiom": "mac",
      "scale": "1x",
      "size": "32x32"
    },
    {
      "idiom": "mac",
      "scale": "2x",
      "size": "32x32"
    },
    {
      "idiom": "mac",
      "scale": "1x",
      "size": "128x128"
    },
    {
      "idiom": "mac",
      "scale": "2x",
      "size": "128x128"
    },
    {
      "idiom": "mac",
      "scale": "1x",
      "size": "256x256"
    },
    {
      "idiom": "mac",
      "scale": "2x",
      "size": "256x256"
    },
    {
      "idiom": "mac",
      "scale": "1x",
      "size": "512x512"
    },
    {
      "idiom": "mac",
      "scale": "2x",
      "size": "512x512"
    }
  ],
  "info": {
    "author": "xcode",
    "version": 1
  }
}
```

- [ ] **Step 3: Verify Xcode sees both targets**

Run:

```bash
xcodebuild -project Ibudo.xcodeproj -list
```

Expected:

```text
Targets:
    Ibudo
    IbudoTests

Schemes:
    Ibudo
```

Review checkpoint: the project exists, has one app target, and has one test target.

---

### Task 2: Add Lifecycle Logging

**Files:**

- Create: `Ibudo/AppLifecycleLogger.swift`
- Test: `IbudoTests/AppLifecycleLoggerTests.swift`

- [ ] **Step 1: Write the lifecycle logger test**

Create `IbudoTests/AppLifecycleLoggerTests.swift`:

```swift
import XCTest
@testable import Ibudo

@MainActor
final class AppLifecycleLoggerTests: XCTestCase {
    func testRecorderKeepsLifecycleEventsInOrder() {
        let recorder = InMemoryLifecycleRecorder()

        recorder.record(.appDidFinishLaunching)
        recorder.record(.mainWindowDidClose)
        recorder.record(.appWillTerminate)

        XCTAssertEqual(
            recorder.events,
            [
                .appDidFinishLaunching,
                .mainWindowDidClose,
                .appWillTerminate,
            ]
        )
    }

    func testEventMessagesAreStable() {
        XCTAssertEqual(LifecycleEvent.appDidFinishLaunching.message, "app.did_finish_launching")
        XCTAssertEqual(LifecycleEvent.mainWindowDidClose.message, "window.main.did_close")
        XCTAssertEqual(LifecycleEvent.appWillTerminate.message, "app.will_terminate")
    }
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppLifecycleLoggerTests CODE_SIGNING_ALLOWED=NO
```

Expected: failure because `LifecycleEvent` and `InMemoryLifecycleRecorder` do not exist.

- [ ] **Step 3: Implement lifecycle logging**

Create `Ibudo/AppLifecycleLogger.swift`:

```swift
import Foundation
import OSLog

enum LifecycleEvent: Equatable, Sendable {
    case appDidFinishLaunching
    case mainWindowDidClose
    case appWillTerminate
    case warning(String)

    var message: String {
        switch self {
        case .appDidFinishLaunching:
            "app.did_finish_launching"
        case .mainWindowDidClose:
            "window.main.did_close"
        case .appWillTerminate:
            "app.will_terminate"
        case let .warning(message):
            "warning.\(message)"
        }
    }
}

protocol AppLifecycleRecording: AnyObject {
    func record(_ event: LifecycleEvent)
}

final class AppLifecycleLogger: AppLifecycleRecording {
    static let shared = AppLifecycleLogger()

    private let logger = Logger(subsystem: "com.ibudo.app", category: "lifecycle")

    func record(_ event: LifecycleEvent) {
        logger.info("\(event.message, privacy: .public)")
    }
}

final class InMemoryLifecycleRecorder: AppLifecycleRecording {
    private(set) var events: [LifecycleEvent] = []

    func record(_ event: LifecycleEvent) {
        events.append(event)
    }
}
```

- [ ] **Step 4: Run the lifecycle logger test and verify it passes**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppLifecycleLoggerTests CODE_SIGNING_ALLOWED=NO
```

Expected: `AppLifecycleLoggerTests` passes.

Review checkpoint: lifecycle events have stable names and a test recorder.

---

### Task 3: Add The Static Theme Baseline

**Files:**

- Create: `Ibudo/IbudoTheme.swift`
- Test: `IbudoTests/IbudoThemeTests.swift`

- [ ] **Step 1: Write the theme token tests**

Create `IbudoTests/IbudoThemeTests.swift`:

```swift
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
    }

    func testFontFallbackKeepsAppLaunchableWithoutMapleMono() {
        XCTAssertNotNil(IbudoTheme.uiFont(size: 14))
        XCTAssertNotNil(IbudoTheme.codeFont(size: 14))
    }
}
```

- [ ] **Step 2: Run the test and verify it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/IbudoThemeTests CODE_SIGNING_ALLOWED=NO
```

Expected: failure because `IbudoTheme` does not exist.

- [ ] **Step 3: Implement the theme baseline**

Create `Ibudo/IbudoTheme.swift`:

```swift
import AppKit
import SwiftUI

enum IbudoTheme {
    static let name = "Gruvbox"
    static let accentHex = "#458588"
    static let backgroundHex = "#282828"
    static let foregroundHex = "#EBDBB2"
    static let uiFontName = "Maple Mono"
    static let codeFontName = "Maple Mono"
    static let translucentSidebarEnabled = true
    static let contrastReference = 60

    static let accent = Color(hex: accentHex)
    static let background = Color(hex: backgroundHex)
    static let foreground = Color(hex: foregroundHex)

    static func uiFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        font(named: uiFontName, size: size, weight: weight)
    }

    static func codeFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        font(named: codeFontName, size: size, weight: weight)
    }

    static func swiftUIFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if NSFont(name: uiFontName, size: size) != nil {
            return .custom(uiFontName, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    private static func font(named name: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if let font = NSFont(name: name, size: size) {
            return font
        }

        return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

extension Color {
    init(hex: String) {
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let scanner = Scanner(string: value)
        var rgb: UInt64 = 0
        scanner.scanHexInt64(&rgb)

        let red = Double((rgb >> 16) & 0xFF) / 255.0
        let green = Double((rgb >> 8) & 0xFF) / 255.0
        let blue = Double(rgb & 0xFF) / 255.0

        self.init(red: red, green: green, blue: blue)
    }
}
```

- [ ] **Step 4: Run the theme tests and verify they pass**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/IbudoThemeTests CODE_SIGNING_ALLOWED=NO
```

Expected: `IbudoThemeTests` passes.

Review checkpoint: the accepted theme/font baseline exists as static app-owned tokens.

---

### Task 4: Add Window Appearance Policy

**Files:**

- Create: `Ibudo/WindowAppearanceController.swift`
- Test: `IbudoTests/WindowAppearancePlanTests.swift`

- [ ] **Step 1: Write the window appearance tests**

Create `IbudoTests/WindowAppearancePlanTests.swift`:

```swift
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
```

- [ ] **Step 2: Run the test and verify it fails**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/WindowAppearancePlanTests CODE_SIGNING_ALLOWED=NO
```

Expected: failure because `WindowAppearancePlan` does not exist.

- [ ] **Step 3: Implement the default window appearance policy**

Create `Ibudo/WindowAppearanceController.swift`:

```swift
import AppKit

struct WindowAppearancePlan: Equatable {
    let title: String
    let isOpaque: Bool
    let backgroundColor: NSColor
    let prefersLiquidGlass: Bool
    let usesPrivateCompositorBlur: Bool

    static let `default` = WindowAppearancePlan(
        title: "Ibudo",
        isOpaque: false,
        backgroundColor: .clear,
        prefersLiquidGlass: true,
        usesPrivateCompositorBlur: false
    )
}

final class WindowAppearanceController {
    private let recorder: AppLifecycleRecording

    init(recorder: AppLifecycleRecording = AppLifecycleLogger.shared) {
        self.recorder = recorder
    }

    @MainActor
    func apply(_ plan: WindowAppearancePlan = .default, to window: NSWindow?) {
        guard let window else {
            recorder.record(.warning("window_appearance_missing_window"))
            return
        }

        window.title = plan.title
        window.isOpaque = plan.isOpaque
        window.backgroundColor = plan.backgroundColor

        if plan.prefersLiquidGlass {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}
```

- [ ] **Step 4: Run the window appearance tests and verify they pass**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/WindowAppearancePlanTests CODE_SIGNING_ALLOWED=NO
```

Expected: `WindowAppearancePlanTests` passes.

Review checkpoint: the AppKit window boundary exists, prefers Liquid Glass-ready chrome, and does not implement private blur.

---

### Task 5: Add SwiftUI App, Delegate, Window Accessor, And Root View

**Files:**

- Create: `Ibudo/IbudoApp.swift`
- Create: `Ibudo/AppDelegate.swift`
- Create: `Ibudo/MainWindowView.swift`
- Create: `Ibudo/WindowAccessor.swift`

- [ ] **Step 1: Implement the AppKit delegate bridge**

Create `Ibudo/AppDelegate.swift`:

```swift
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let recorder: AppLifecycleRecording
    private var mainWindowCloseObserver: NSObjectProtocol?

    override convenience init() {
        self.init(recorder: AppLifecycleLogger.shared)
    }

    init(recorder: AppLifecycleRecording) {
        self.recorder = recorder
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        recorder.record(.appDidFinishLaunching)
        NSApp.setActivationPolicy(.regular)
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.record(.appWillTerminate)
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            sender.windows.first?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func observeMainWindow(_ window: NSWindow) {
        if let mainWindowCloseObserver {
            NotificationCenter.default.removeObserver(mainWindowCloseObserver)
        }

        mainWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak recorder] _ in
            recorder?.record(.mainWindowDidClose)
        }
    }
}
```

- [ ] **Step 2: Implement the window accessor**

Create `Ibudo/WindowAccessor.swift`:

```swift
import AppKit
import SwiftUI

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        resolveWindow(from: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        resolveWindow(from: nsView)
    }

    private func resolveWindow(from view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            onResolve(window)
        }
    }
}
```

- [ ] **Step 3: Implement the minimal root view**

Create `Ibudo/MainWindowView.swift`:

```swift
import AppKit
import SwiftUI

struct MainWindowView: View {
    let onWindowResolved: (NSWindow) -> Void

    var body: some View {
        ZStack {
            IbudoTheme.background
                .opacity(0.82)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(IbudoTheme.accent)
                        .frame(width: 8, height: 34)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ibudo")
                            .font(IbudoTheme.swiftUIFont(size: 30, weight: .semibold))
                        Text("Buildable macOS app skeleton")
                            .font(IbudoTheme.swiftUIFont(size: 16))
                            .opacity(0.72)
                    }
                }
            }
            .foregroundStyle(IbudoTheme.foreground)
            .padding(28)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(IbudoTheme.foreground.opacity(0.12), lineWidth: 1)
            )
        }
        .frame(minWidth: 900, minHeight: 600)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .containerBackground(.thickMaterial, for: .window)
        .background(WindowAccessor(onResolve: onWindowResolved))
    }
}

#Preview {
    MainWindowView { _ in }
}
```

- [ ] **Step 4: Implement the SwiftUI app entry point**

Create `Ibudo/IbudoApp.swift`:

```swift
import SwiftUI

@main
struct IbudoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let windowAppearanceController = WindowAppearanceController()

    var body: some Scene {
        WindowGroup {
            MainWindowView { window in
                windowAppearanceController.apply(to: window)
                appDelegate.observeMainWindow(window)
            }
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
```

- [ ] **Step 5: Build the app**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: build succeeds.

Review checkpoint: the app target compiles and has one minimal SwiftUI window.

---

### Task 6: Run Full Test And Build Verification

**Files:**

- Modify only if prior verification exposes a defect.

- [ ] **Step 1: Run the full test target**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: all tests pass.

- [ ] **Step 2: Run a clean build into a local derived data path**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-01-derived CODE_SIGNING_ALLOWED=NO
```

Expected: build succeeds and creates:

```text
/tmp/ibudo-app-shell-01-derived/Build/Products/Debug/Ibudo.app
```

Review checkpoint: test and clean build evidence are available.

---

### Task 7: Runtime Launch Evidence

**Files:**

- Modify only if runtime evidence exposes a defect.

- [ ] **Step 1: Launch the built app**

Run:

```bash
open -n /tmp/ibudo-app-shell-01-derived/Build/Products/Debug/Ibudo.app
```

Expected:

```text
One native macOS window opens.
Window title is Ibudo.
Window content shows the Gruvbox/Maple Mono themed Ibudo skeleton.
```

- [ ] **Step 2: Observe lifecycle logs**

Run:

```bash
log stream --predicate 'subsystem == "com.ibudo.app" && category == "lifecycle"' --style compact --timeout 20
```

Expected after launch:

```text
app.did_finish_launching
```

Close the app window during the log stream.

Expected after close:

```text
window.main.did_close
```

- [ ] **Step 3: Quit the app and observe termination**

Run:

```bash
osascript -e 'tell application "Ibudo" to quit'
```

Expected in the lifecycle log:

```text
app.will_terminate
```

Review checkpoint: runtime evidence confirms one native window and lifecycle logging.

---

### Task 8: Record Completion Evidence

**Files:**

- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Update the task completion tracker**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, update only the `app-shell.01` row:

```markdown
| `app-shell.01` | Buildable macOS App Skeleton | App Shell | Complete | `docs/specs/2026-06-02-ibudo-app-shell-01-design.md`; `docs/plans/2026-06-02-ibudo-app-shell-01.md`; build/test/runtime evidence from implementation notes |
```

- [ ] **Step 2: Add concise implementation evidence**

Create `docs/specs/2026-06-02-ibudo-app-shell-01-completion.md`:

````markdown
# Ibudo App Shell 01 Completion Evidence

Date: 2026-06-02

## Evidence

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
Result: PASS

xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-01-derived CODE_SIGNING_ALLOWED=NO
Result: PASS

Runtime launch:
/tmp/ibudo-app-shell-01-derived/Build/Products/Debug/Ibudo.app opened one native window titled Ibudo.

Lifecycle log observations:
app.did_finish_launching
window.main.did_close
app.will_terminate
```

## Scope Confirmation

The first window used the static Gruvbox/Maple Mono visual baseline and Liquid Glass-ready material/window policy.

No workspaces, tabs, panes, terminal runtime, storage, restore, command registry, settings, keymaps, theme picker, or private compositor blur were added.
````

- [ ] **Step 3: Verify tracker and evidence files are present**

Run:

```bash
test -f docs/specs/2026-06-02-ibudo-app-shell-01-completion.md
test -f docs/specs/2026-06-02-ibudo-task-completion.md
test -f docs/plans/2026-06-02-ibudo-app-shell-01.md
```

Expected: all commands exit with status `0`.

Review checkpoint: completion status is backed by evidence.

---

## Final Verification

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -derivedDataPath /tmp/ibudo-app-shell-01-derived CODE_SIGNING_ALLOWED=NO
```

Expected:

```text
All tests pass.
The app builds from a clean checkout.
```

Then launch:

```bash
open -n /tmp/ibudo-app-shell-01-derived/Build/Products/Debug/Ibudo.app
```

Expected:

```text
One native macOS window opens.
Startup and close lifecycle events are observable through OSLog.
```

Stop and ask for help if project generation, signing, app launch, or lifecycle logging cannot be verified after two focused fixes.
