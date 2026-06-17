# Ibudo Terminal 03 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement `terminal.03: Terminal Config Sandwich` so local Ghostty-backed terminal panes launch and explicitly reload with Ibudo defaults, imported Ghostty config, explicit Ibudo TOML overrides, pane overrides, and app-required runtime overrides in the documented order.

**Architecture:** Keep configuration loading in `IbudoStorage`, Ghostty-compatible config rendering and runtime application in `IbudoTerminalRuntime`, and app wiring in `Ibudo`. Add `terminal.reload_config` as a command-palette action with no default keymap binding. Reload updates existing terminal handles in place, reports diagnostics, and never recreates pane lifecycle state.

**Tech Stack:** Swift 6, XCTest, AppKit, `libghostty-spm` (`GhosttyTerminal`), XcodeGen `project.yml`, Ibudo Activity Events, Ibudo runtime traces.

---

## Ground Rules

- Do not commit unless the user explicitly asks.
- Do not add a default keymap binding for `terminal.reload_config`.
- Do not add settings UI, file watchers, hot reload, shortcut recorder, terminal key handling, clipboard behavior, SSH config, terminal metadata, restore, or visual/UI testing.
- The user owns UI/visual verification.
- Every test command must include `-enableCodeCoverage NO`.
- If new source files are added, update `project.yml` only when target membership changes, then run `just generate`.
- Do not leave large build artifacts under `/private/tmp`.

## Test Gate Map

Use the narrowest gate that proves the behavior:

- `IbudoUnitTests`: pure storage/config parsing, config rendering, terminal runtime model/adapter contracts, action catalog registration, and redaction policy.
- `IbudoComponentTests`: app bootstrap wiring, command dispatch/action handler wiring, runtime coordinator behavior that imports the `Ibudo` app module, and terminal bootstrap request construction.
- `IbudoIntegrationTests`: launched-app or real-runtime acceptance that cannot be proven in unit/component tests. For this task, integration is automated and non-visual only; the user owns UI/visual verification.

Do not run the aggregate `Ibudo` test scheme as a substitute for declaring the intended gate in this plan.

## File Map

Create:

- `IbudoTerminalRuntime/TerminalConfig/TerminalConfigContracts.swift`
- `IbudoTerminalRuntime/TerminalConfig/TerminalConfigSandwichRenderer.swift`
- `IbudoTerminalRuntime/TerminalConfig/TerminalConfigReloadContracts.swift`
- `Ibudo/TerminalConfigRuntimeBridge.swift`
- `Ibudo/TerminalConfigReloadCoordinator.swift`
- `IbudoTests/Configuration/TerminalConfigSourcePresenceTests.swift`
- `IbudoTests/TerminalRuntime/TerminalConfigSandwichRendererTests.swift`
- `IbudoTests/TerminalRuntime/TerminalRuntimeConfigReloadTests.swift`
- `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`

Modify:

- `docs/specs/2026-06-16-ibudo-terminal-03-design.md`
- `docs/specs/2026-06-02-ibudo-task-completion.md`
- `project.yml`
- `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- `IbudoStorage/Configuration/ConfigurationBootstrapper.swift`
- `IbudoStorage/Configuration/ConfigurationDiagnostic.swift`
- `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
- `Ibudo/TerminalRuntimeBootstrap.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/BuiltInShellActions.swift`
- `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- `IbudoTests/Configuration/ConfigurationBootstrapperTests.swift`
- `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- `IbudoTests/TerminalRuntimeBootstrapTests.swift`

## Task 1: Track Explicit Ibudo TOML Terminal Profile Keys

**Files:**

- Modify: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationBootstrapper.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationDiagnostic.swift`
- Test: `IbudoTests/Configuration/TerminalConfigSourcePresenceTests.swift`
- Test: `IbudoTests/Configuration/ConfigurationBootstrapperTests.swift`

- [ ] **Step 1: Add failing tests for terminal config source presence**

Add `IbudoTests/Configuration/TerminalConfigSourcePresenceTests.swift`:

```swift
import IbudoStorage
import XCTest

final class TerminalConfigSourcePresenceTests: XCTestCase {
  func testMissingTerminalProfileKeysAreNotExplicitOverrides() throws {
    let url = try writeConfig(
      """
      [ghostty]
      config_path = "~/.config/ghostty/config"
      read_user_config = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.font_size"))
    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.shell_integration"))
  }

  func testPresentTerminalProfileKeysAreExplicitOverridesEvenWhenTheyEqualDefaults() throws {
    let url = try writeConfig(
      """
      [terminal.profile.global]
      font_family = "Maple Mono"
      font_size = 13
      shell_integration = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.font_size"))
    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.shell_integration"))
  }

  private func writeConfig(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-config-presence-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}
```

- [ ] **Step 2: Run the new tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalConfigSourcePresenceTests
```

Expected: fail because `sourcePresence` does not exist.

- [ ] **Step 3: Add source-presence contracts**

In `IbudoStorage/Configuration/IbudoConfigLoader.swift`, extend the load result:

```swift
public struct ConfigurationSourcePresence: Equatable, Sendable {
  private let keys: Set<String>

  public init(_ keys: Set<String> = []) {
    self.keys = keys
  }

  public func contains(_ key: String) -> Bool {
    keys.contains(key)
  }

  public var allKeys: Set<String> {
    keys
  }
}

public struct IbudoConfigLoadResult: Equatable, Sendable {
  public let config: IbudoConfig
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]
  public let sourcePresence: ConfigurationSourcePresence
}
```

In `loadConfig(from:)`, return `ConfigurationSourcePresence(Set(values.keys))` on successful parse and empty presence on fallback/defaulted results.

- [ ] **Step 4: Carry source presence through bootstrap and reload**

In `ConfigurationBootstrapResult`, add:

```swift
public let configSourcePresence: ConfigurationSourcePresence
```

Set it from `configResult.sourcePresence` in `bootstrap()` and `reload(previousValid:)`. When reload keeps the previous valid config because the new file is invalid, also keep `previousValid.configSourcePresence`.

- [ ] **Step 5: Update existing bootstrap tests**

Update `ConfigurationBootstrapperTests` initializers for `ConfigurationBootstrapResult` to pass `configSourcePresence: .init()` where needed.

- [ ] **Step 6: Run focused configuration tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalConfigSourcePresenceTests -only-testing:IbudoUnitTests/ConfigurationBootstrapperTests -only-testing:IbudoUnitTests/IbudoConfigLoaderTests
```

Expected: pass.

## Task 2: Add Terminal Config Sandwich Contracts And Renderer

**Files:**

- Create: `IbudoTerminalRuntime/TerminalConfig/TerminalConfigContracts.swift`
- Create: `IbudoTerminalRuntime/TerminalConfig/TerminalConfigSandwichRenderer.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeDebugSnapshot.swift`
- Modify: `project.yml`
- Test: `IbudoTests/TerminalRuntime/TerminalConfigSandwichRendererTests.swift`

- [ ] **Step 1: Add failing renderer tests**

Add `IbudoTests/TerminalRuntime/TerminalConfigSandwichRendererTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

final class TerminalConfigSandwichRendererTests: XCTestCase {
  func testRendersLayersInDocumentedOrder() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: "/Users/example/.config/ghostty/config",
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [
          .fontFamily("Commit Mono"),
          .fontSize(15),
          .shellIntegration(false),
        ],
        paneOverrides: [.custom("cursor-style", "bar")],
        runtimeEnvironment: [
          "IBUDO_PANE_ID": "pane-1",
          "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        ]
      ))

    XCTAssertLessThan(
      rendered.contents.range(of: "# ibudo defaults")!.lowerBound,
      rendered.contents.range(of: #"config-file = "/Users/example/.config/ghostty/config""#)!.lowerBound
    )
    XCTAssertLessThan(
      rendered.contents.range(of: #"config-file = "/Users/example/.config/ghostty/config""#)!.lowerBound,
      rendered.contents.range(of: "font-family = \"Commit Mono\"")!.lowerBound
    )
    XCTAssertLessThan(
      rendered.contents.range(of: "font-family = \"Commit Mono\"")!.lowerBound,
      rendered.contents.range(of: "cursor-style = bar")!.lowerBound
    )
    XCTAssertTrue(rendered.contents.hasSuffix("env = IBUDO_WORKSPACE_TAB_ID=tab-1\n"))
  }

  func testRuntimeOverridesAlwaysWin() {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil,
        shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.custom("background-opacity", "0.8")],
        paneOverrides: [.custom("background-blur", "40")],
        runtimeEnvironment: [:]
      ))

    XCTAssertTrue(rendered.contents.contains("background-opacity = 0\n"))
    XCTAssertTrue(rendered.contents.contains("background-blur = 0\n"))
    XCTAssertEqual(rendered.layerNames, ["ibudo_defaults", "ibudo_toml", "pane_overrides", "runtime_overrides"])
  }
}
```

- [ ] **Step 2: Run the renderer tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalConfigSandwichRendererTests
```

Expected: fail because renderer types do not exist.

- [ ] **Step 3: Add renderer contracts**

Create `IbudoTerminalRuntime/TerminalConfig/TerminalConfigContracts.swift`:

```swift
import Foundation

public enum TerminalConfigOverride: Equatable, Sendable {
  case fontFamily(String)
  case fontSize(Double)
  case shellIntegration(Bool)
  case custom(String, String)
}

public struct TerminalConfigSandwichRequest: Equatable, Sendable {
  public var importedGhosttyConfigPath: String?
  public var shouldReadImportedGhosttyConfig: Bool
  public var explicitIbudoOverrides: [TerminalConfigOverride]
  public var paneOverrides: [TerminalConfigOverride]
  public var runtimeEnvironment: [String: String]

  public init(
    importedGhosttyConfigPath: String?,
    shouldReadImportedGhosttyConfig: Bool,
    explicitIbudoOverrides: [TerminalConfigOverride] = [],
    paneOverrides: [TerminalConfigOverride] = [],
    runtimeEnvironment: [String: String] = [:]
  ) {
    self.importedGhosttyConfigPath = importedGhosttyConfigPath
    self.shouldReadImportedGhosttyConfig = shouldReadImportedGhosttyConfig
    self.explicitIbudoOverrides = explicitIbudoOverrides
    self.paneOverrides = paneOverrides
    self.runtimeEnvironment = runtimeEnvironment
  }
}

public struct EffectiveTerminalConfiguration: Equatable, Sendable {
  public var contents: String
  public var fingerprint: String
  public var layerNames: [String]

  public init(contents: String, fingerprint: String, layerNames: [String]) {
    self.contents = contents
    self.fingerprint = fingerprint
    self.layerNames = layerNames
  }
}
```

- [ ] **Step 4: Add the sandwich renderer**

Create `IbudoTerminalRuntime/TerminalConfig/TerminalConfigSandwichRenderer.swift`:

```swift
import Foundation

public struct TerminalConfigSandwichRenderer: Sendable {
  public init() {}

  public func render(_ request: TerminalConfigSandwichRequest) -> EffectiveTerminalConfiguration {
    var sections: [(name: String, lines: [String])] = []
    sections.append(("ibudo_defaults", ["# ibudo defaults", "cursor-style = block", "cursor-style-blink = true"]))

    if request.shouldReadImportedGhosttyConfig, let path = request.importedGhosttyConfigPath, !path.isEmpty {
      sections.append(("imported_ghostty", [#"config-file = "\#(escape(path))""#]))
    }

    let ibudoLines = request.explicitIbudoOverrides.map(render)
    if !ibudoLines.isEmpty {
      sections.append(("ibudo_toml", ibudoLines))
    }

    let paneLines = request.paneOverrides.map(render)
    if !paneLines.isEmpty {
      sections.append(("pane_overrides", paneLines))
    }

    sections.append(("runtime_overrides", runtimeOverrideLines(environment: request.runtimeEnvironment)))

    let contents = sections
      .flatMap { section in ["# \(section.name)"] + section.lines }
      .joined(separator: "\n") + "\n"

    return EffectiveTerminalConfiguration(
      contents: contents,
      fingerprint: stableFingerprint(contents),
      layerNames: sections.map(\.name)
    )
  }

  private func render(_ override: TerminalConfigOverride) -> String {
    switch override {
    case .fontFamily(let value):
      #"font-family = "\#(escape(value))""#
    case .fontSize(let value):
      "font-size = \(format(value))"
    case .shellIntegration(let enabled):
      "shell-integration = \(enabled)"
    case .custom(let key, let value):
      "\(key) = \(value)"
    }
  }

  private func runtimeOverrideLines(environment: [String: String]) -> [String] {
    var lines = [
      "background-opacity = 0",
      "background-blur = 0",
    ]
    for pair in environment.sorted(by: { $0.key < $1.key }) {
      guard canRenderEnv(pair.key), canRenderEnv(pair.value) else {
        continue
      }
      lines.append("env = \(pair.key)=\(pair.value)")
    }
    return lines
  }

  private func canRenderEnv(_ value: String) -> Bool {
    !value.isEmpty && !value.contains("\n") && !value.contains("\r") && !value.contains("\0")
  }

  private func escape(_ value: String) -> String {
    value.replacingOccurrences(of: #"\"#, with: #"\\"#)
      .replacingOccurrences(of: #"""#, with: #"\""#)
  }

  private func format(_ value: Double) -> String {
    value.rounded() == value ? "\(Int(value))" : "\(value)"
  }

  private func stableFingerprint(_ contents: String) -> String {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in contents.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }
}
```

- [ ] **Step 5: Extend debug snapshots**

Add to `TerminalRuntimeDebugSnapshot`:

```swift
public var configFingerprint: String?
public var configLayerNames: [String]
```

Default `configLayerNames` to `[]`.

- [ ] **Step 6: Ensure new test files are in the project**

If `project.yml` does not automatically include the new test files in the right target, update the relevant test target source lists, then run:

```sh
just generate
```

Expected: `Ibudo.xcodeproj` regenerates successfully.

- [ ] **Step 7: Run renderer tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalConfigSandwichRendererTests
```

Expected: pass.

## Task 3: Thread Effective Config Into Terminal Launch

**Files:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
- Create: `Ibudo/TerminalConfigRuntimeBridge.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Test: `IbudoTests/TerminalRuntime/GhosttyTerminalRuntimeSPMTests.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`

- [ ] **Step 1: Add failing launch-config tests**

In `GhosttyTerminalRuntimeSPMTests`, add:

```swift
func testGhosttySPMAdapterUsesEffectiveTerminalConfiguration() {
  let adapter = GhosttyTerminalRuntimeAdapter()
  let paneID = PaneContentID("pane-config")

  _ = adapter.prepare(
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneIndex: 1,
      requestedCWD: "/tmp",
      environment: ["IBUDO_PANE_ID": "pane-config"],
      effectiveConfiguration: EffectiveTerminalConfiguration(
        contents: "font-size = 17\nbackground-opacity = 0\n",
        fingerprint: "config-17",
        layerNames: ["ibudo_toml", "runtime_overrides"]
      )
    ))

  XCTAssertTrue(adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
  XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.configFingerprint, "config-17")
}
```

In `TerminalRuntimeBootstrapTests`, add:

```swift
func testPreparePassesResolvedEffectiveTerminalConfiguration() {
  let adapter = RecordingTerminalRuntimeAdapter()
  let registry = TerminalRuntimeRegistry(adapter: adapter)
  let bootstrap = TerminalRuntimeBootstrap(
    registry: registry,
    defaultTerminalCWD: "/Users/example",
    configResolver: { _, environment, _ in
      EffectiveTerminalConfiguration(
        contents: "font-size = 18\n",
        fingerprint: environment["IBUDO_PANE_ID"] ?? "missing",
        layerNames: ["ibudo_toml"]
      )
    }
  )

  bootstrap.prepare(terminalPaneRecord(id: "pane-1"), in: "tab-1")

  XCTAssertEqual(adapter.lastRequest?.effectiveConfiguration?.contents, "font-size = 18\n")
  XCTAssertEqual(adapter.lastRequest?.effectiveConfiguration?.fingerprint, "pane-1")
}
```

- [ ] **Step 2: Run launch-config tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoComponentTests/TerminalRuntimeBootstrapTests/testPreparePassesResolvedEffectiveTerminalConfiguration
```

Expected: fail because launch requests do not carry effective config.

- [ ] **Step 3: Extend launch request**

In `LocalTerminalLaunchRequest`, add:

```swift
public var effectiveConfiguration: EffectiveTerminalConfiguration?
```

Add it to the initializer with default `nil` so existing callers keep compiling.

- [ ] **Step 4: Apply effective config in Ghostty adapter**

In `GhosttyTerminalRuntimeAdapter.prepare(_:)`, replace the current `TerminalViewState(terminalConfiguration:)` construction with:

```swift
let effectiveConfiguration = request.effectiveConfiguration
  ?? EffectiveTerminalConfiguration(
    contents: GhosttyLaunchEnvironment.terminalConfiguration(for: launchEnvironment).rendered,
    fingerprint: "environment-only",
    layerNames: ["runtime_overrides"]
  )
let viewState = TerminalViewState(configSource: .generated(effectiveConfiguration.contents))
```

Keep `TerminalSurfaceOptions(backend: .exec, workingDirectory: request.requestedCWD, context: .split)` unchanged.

Store `effectiveConfiguration` on `GhosttyTerminalHandle` and expose `configFingerprint` and `configLayerNames` in `debugSnapshot`.

- [ ] **Step 5: Add the app-side resolver bridge**

Create `Ibudo/TerminalConfigRuntimeBridge.swift`:

```swift
import Foundation
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

typealias TerminalRuntimeConfigResolver =
  @MainActor (
    PaneContentRecord,
    [String: String],
    ConfigurationBootstrapResult?
  ) -> EffectiveTerminalConfiguration

@MainActor
struct TerminalConfigRuntimeBridge {
  let renderer: TerminalConfigSandwichRenderer

  init(renderer: TerminalConfigSandwichRenderer = TerminalConfigSandwichRenderer()) {
    self.renderer = renderer
  }

  func resolve(
    paneContent: PaneContentRecord,
    environment: [String: String],
    configuration: ConfigurationBootstrapResult?
  ) -> EffectiveTerminalConfiguration {
    guard let configuration else {
      return renderer.render(
        TerminalConfigSandwichRequest(
          importedGhosttyConfigPath: nil,
          shouldReadImportedGhosttyConfig: false,
          runtimeEnvironment: environment
        ))
    }

    let config = configuration.config
    let presence = configuration.configSourcePresence
    var overrides: [TerminalConfigOverride] = []
    if presence.contains("terminal.profile.global.font_family") {
      overrides.append(.fontFamily(config.terminal.global.fontFamily))
    }
    if presence.contains("terminal.profile.global.font_size") {
      overrides.append(.fontSize(config.terminal.global.fontSize))
    }
    if presence.contains("terminal.profile.global.shell_integration") {
      overrides.append(.shellIntegration(config.terminal.global.shellIntegration))
    }

    return renderer.render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: expandTilde(config.ghostty.configPath),
        shouldReadImportedGhosttyConfig: config.ghostty.readUserConfig,
        explicitIbudoOverrides: overrides,
        paneOverrides: [],
        runtimeEnvironment: environment
      ))
  }

  private func expandTilde(_ path: String) -> String {
    guard path == "~" || path.hasPrefix("~/") else { return path }
    return NSString(string: path).expandingTildeInPath
  }
}
```

- [ ] **Step 6: Wire resolver through bootstrap**

In `TerminalRuntimeBootstrap`, store `configuration: ConfigurationBootstrapResult?` and `configResolver: TerminalRuntimeConfigResolver?`. When building `LocalTerminalLaunchRequest`, compute `environment` first, then pass:

```swift
effectiveConfiguration: configResolver?(paneContent, environment, configuration)
```

In `RuntimeLaunchBootstrap`, construct `TerminalConfigRuntimeBridge()` and pass its resolver to `TerminalRuntimeBootstrap`.

- [ ] **Step 7: Run launch threading tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/GhosttyTerminalRuntimeSPMTests/testGhosttySPMAdapterUsesEffectiveTerminalConfiguration
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoComponentTests/TerminalRuntimeBootstrapTests/testPreparePassesResolvedEffectiveTerminalConfiguration
```

Expected: pass.

## Task 4: Add Runtime Config Reload API

**Files:**

- Create: `IbudoTerminalRuntime/TerminalConfig/TerminalConfigReloadContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
- Test: `IbudoTests/TerminalRuntime/TerminalRuntimeConfigReloadTests.swift`

- [ ] **Step 1: Add failing registry reload tests**

Add `IbudoTests/TerminalRuntime/TerminalRuntimeConfigReloadTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

final class TerminalRuntimeConfigReloadTests: XCTestCase {
  func testReloadUpdatesLiveHandleWithoutReprepare() {
    let adapter = RecordingReloadingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

    let result = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(
        contents: "font-size = 19\n",
        fingerprint: "font-19",
        layerNames: ["ibudo_toml"]
      ),
      for: paneID,
      source: .explicitAction
    )

    XCTAssertEqual(result, .applied(paneID, fingerprint: "font-19"))
    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertEqual(adapter.reloadCallCount, 1)
  }

  func testFailedReloadKeepsPreviousConfig() {
    let adapter = RecordingReloadingTerminalRuntimeAdapter(reloadResult: .failed(
      TerminalConfigReloadFailure(
        paneContentID: "pane-1",
        diagnosticCode: "terminal_config_runtime_rejected",
        message: "invalid config"
      )))
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-1")
    _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

    let result = registry.reloadConfiguration(
      EffectiveTerminalConfiguration(contents: "not-a-real-option = true\n", fingerprint: "bad", layerNames: ["ibudo_toml"]),
      for: paneID,
      source: .explicitAction
    )

    XCTAssertEqual(result.failure?.diagnosticCode, "terminal_config_runtime_rejected")
    XCTAssertEqual(adapter.lastAcceptedFingerprint, nil)
  }
}
```

- [ ] **Step 2: Run reload tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalRuntimeConfigReloadTests
```

Expected: fail because reload contracts do not exist.

- [ ] **Step 3: Add reload contracts**

Create `IbudoTerminalRuntime/TerminalConfig/TerminalConfigReloadContracts.swift`:

```swift
import IbudoCore

public enum TerminalConfigReloadSource: String, Equatable, Sendable {
  case explicitAction = "explicit_action"
}

public struct TerminalConfigReloadFailure: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var diagnosticCode: String
  public var message: String

  public init(paneContentID: PaneContentID, diagnosticCode: String, message: String) {
    self.paneContentID = paneContentID
    self.diagnosticCode = diagnosticCode
    self.message = message
  }
}

public enum TerminalConfigReloadResult: Equatable, Sendable {
  case applied(PaneContentID, fingerprint: String)
  case unchanged(PaneContentID, fingerprint: String)
  case skipped(PaneContentID, reason: String)
  case failed(TerminalConfigReloadFailure)

  public var failure: TerminalConfigReloadFailure? {
    if case .failed(let failure) = self { return failure }
    return nil
  }
}

@MainActor
public protocol TerminalRuntimeConfigurationReloadingAdapter: AnyObject {
  func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult
}
```

- [ ] **Step 4: Add registry reload method**

In `TerminalRuntimeRegistry`, add:

```swift
public func reloadConfiguration(
  _ configuration: EffectiveTerminalConfiguration,
  for paneContentID: PaneContentID,
  source: TerminalConfigReloadSource
) -> TerminalConfigReloadResult {
  guard isLive(paneContentID) else {
    return .skipped(paneContentID, reason: "terminal_not_running")
  }
  guard let adapter = adapter as? TerminalRuntimeConfigurationReloadingAdapter else {
    return .failed(
      TerminalConfigReloadFailure(
        paneContentID: paneContentID,
        diagnosticCode: "terminal_config_reload_unsupported",
        message: "Terminal runtime does not support config reload."
      ))
  }
  let result = adapter.reloadConfiguration(configuration, for: paneContentID, source: source)
  record("terminal.config.reload", paneContentID: paneContentID)
  return result
}
```

- [ ] **Step 5: Implement adapter reload behavior**

Make `GhosttyTerminalRuntimeAdapter` conform to `TerminalRuntimeConfigurationReloadingAdapter`. For a live handle, call:

```swift
let didApply = handle.viewState.controller.updateConfigSource(.generated(configuration.contents))
```

If `didApply` is true, store the new configuration on the handle and return `.applied`. If false, leave the stored configuration unchanged and return `.failed` with `terminal_config_runtime_rejected`.

Make `HeadlessTerminalRuntimeAdapter` return `.applied` for existing handles. Make `UnavailableTerminalRuntimeAdapter` return `.failed` with `terminal_config_reload_unsupported`.

- [ ] **Step 6: Run reload tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalRuntimeConfigReloadTests -only-testing:IbudoUnitTests/GhosttyTerminalRuntimeSPMTests
```

Expected: pass.

## Task 5: Add App Reload Coordinator And `terminal.reload_config` Action

**Files:**

- Create: `Ibudo/TerminalConfigReloadCoordinator.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/BuiltInShellActions.swift`
- Modify: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Test: `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`

- [ ] **Step 1: Add failing command catalog tests**

In `BuiltInActionCatalogTests`, add:

```swift
func testTerminalReloadConfigIsRegisteredForPaletteWithoutDefaultKeymapBinding() throws {
  let registry = try ActionRegistry.builtIns()
  let descriptor = try XCTUnwrap(registry.descriptor(for: "terminal.reload_config"))

  XCTAssertEqual(descriptor.title, "Reload Terminal Config")
  XCTAssertEqual(descriptor.category, .terminal)
  XCTAssertEqual(descriptor.context, .workspace)
  XCTAssertTrue(descriptor.sideEffects.contains(.mutatesConfig))
  XCTAssertFalse(descriptor.requiresConfirmation)

  let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))
  XCTAssertFalse(keymapActionIDs.contains("terminal.reload_config"))
}
```

- [ ] **Step 2: Add failing coordinator tests**

Add `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`:

```swift
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import Ibudo

final class TerminalConfigReloadCoordinatorTests: XCTestCase {
  func testReloadAppliesConfigToLiveTerminalPanes() throws {
    let harness = try TerminalConfigReloadHarness.make()

    let result = harness.coordinator.reload(configuration: harness.configuration)

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(result.failedCount, 0)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
  }

  func testReloadActionSucceedsWhenCoordinatorAppliesConfig() throws {
    let harness = try TerminalConfigReloadHarness.make()
    let actions = TerminalConfigActionHandlers.reloadBacked(harness.coordinator, configuration: harness.configuration)

    let result = actions.reloadConfig(ActionContextSnapshot())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
  }
}
```

- [ ] **Step 3: Run command/coordinator tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/BuiltInActionCatalogTests/testTerminalReloadConfigIsRegisteredForPaletteWithoutDefaultKeymapBinding
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoComponentTests/TerminalConfigReloadCoordinatorTests
```

Expected: fail because action and coordinator do not exist.

- [ ] **Step 4: Add terminal config action handlers**

In `IbudoCommands/BuiltInShellActions.swift`, add:

```swift
public struct TerminalConfigActionHandlers: Sendable {
  public let reloadConfigAvailability: ActionAvailabilityEvaluator
  public let reloadConfig: @Sendable (ActionContextSnapshot) -> ActionDispatchResult

  public init(
    reloadConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    reloadConfig: @escaping @Sendable (ActionContextSnapshot) -> ActionDispatchResult
  ) {
    self.reloadConfigAvailability = reloadConfigAvailability
    self.reloadConfig = reloadConfig
  }

  public static let unavailable = TerminalConfigActionHandlers(
    reloadConfigAvailability: { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Terminal config reload is not available yet.",
          diagnosticCode: "missing_terminal_config_reload_runtime"
        ))
    },
    reloadConfig: { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Terminal config reload is not available.",
          diagnosticCode: "missing_terminal_config_reload_runtime"
        ))
    }
  )
}
```

- [ ] **Step 5: Register `terminal.reload_config`**

In `ActionRegistry.builtIns(...)` and `BuiltInActions.descriptors(...)`, add a `terminalConfigActions: TerminalConfigActionHandlers = .unavailable` parameter.

Add this descriptor to built-ins:

```swift
descriptor(
  id: "terminal.reload_config",
  title: "Reload Terminal Config",
  category: .terminal,
  context: .workspace,
  sideEffects: [.mutatesConfig],
  recordsActivity: true,
  availability: terminalConfigActions.reloadConfigAvailability,
  handler: { _, context, _ in terminalConfigActions.reloadConfig(context) }
)
```

Do not modify `IbudoStorage/Configuration/IbudoKeymap.swift`.

- [ ] **Step 6: Add app reload coordinator**

Create `Ibudo/TerminalConfigReloadCoordinator.swift`:

```swift
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
struct TerminalConfigReloadSummary: Equatable {
  var appliedCount: Int = 0
  var unchangedCount: Int = 0
  var skippedCount: Int = 0
  var failedCount: Int = 0
}

@MainActor
final class TerminalConfigReloadCoordinator {
  private let store: WorkspaceTabStore
  private let registry: TerminalRuntimeRegistry
  private let bridge: TerminalConfigRuntimeBridge
  private let activityEventStore: ActivityEventStore?

  init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    bridge: TerminalConfigRuntimeBridge = TerminalConfigRuntimeBridge(),
    activityEventStore: ActivityEventStore? = nil
  ) {
    self.store = store
    self.registry = registry
    self.bridge = bridge
    self.activityEventStore = activityEventStore
  }

  func reload(configuration: ConfigurationBootstrapResult?) -> TerminalConfigReloadSummary {
    var summary = TerminalConfigReloadSummary()
    for tab in store.tabs {
      for pane in tab.paneContents where pane.kind == .terminal {
        let environment = TerminalRuntimeBootstrap.terminalEnvironment(
          for: pane,
          in: tab.id
        )
        let effective = bridge.resolve(
          paneContent: pane,
          environment: environment,
          configuration: configuration
        )
        let result = registry.reloadConfiguration(effective, for: pane.id, source: .explicitAction)
        record(result, summary: &summary)
      }
    }
    recordActivity(summary)
    return summary
  }

  private func record(_ result: TerminalConfigReloadResult, summary: inout TerminalConfigReloadSummary) {
    switch result {
    case .applied:
      summary.appliedCount += 1
    case .unchanged:
      summary.unchangedCount += 1
    case .skipped:
      summary.skippedCount += 1
    case .failed:
      summary.failedCount += 1
    }
  }

  private func recordActivity(_ summary: TerminalConfigReloadSummary) {
    guard let activityEventStore else { return }
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.config.reload",
        severity: summary.failedCount == 0 ? .info : .error,
        status: summary.failedCount == 0 ? .succeeded : .failed,
        summary: "Terminal config reload finished",
        diagnosticCode: summary.failedCount == 0 ? "terminal_config_reload_succeeded" : "terminal_config_runtime_rejected",
        recovery: summary.failedCount == 0 ? nil : .needsUserAction
      )
    )
  }
}
```

If `TerminalRuntimeBootstrap.terminalEnvironment` is currently private, extract the environment building logic into a `static` helper used by both bootstrap and coordinator.

- [ ] **Step 7: Wire the action into runtime bootstrap**

In `RuntimeLaunchBootstrap`, create the coordinator after terminal runtime bootstrap and before action registry construction:

```swift
let terminalConfigReloadCoordinator = TerminalConfigReloadCoordinator(
  store: workspaceTabStore,
  registry: terminalRuntimeRegistry,
  activityEventStore: activityEventStore
)
let terminalConfigActions = TerminalConfigActionHandlers.reloadBacked(
  terminalConfigReloadCoordinator,
  configuration: configuration
)
```

Add an extension in `Ibudo/TerminalConfigReloadCoordinator.swift`:

```swift
extension TerminalConfigActionHandlers {
  @MainActor
  static func reloadBacked(
    _ coordinator: TerminalConfigReloadCoordinator,
    configuration: ConfigurationBootstrapResult?
  ) -> TerminalConfigActionHandlers {
    TerminalConfigActionHandlers(
      reloadConfig: { _ in
        guard Thread.isMainThread else {
          return .failed(
            ActionDispatchFailure(
              message: "Terminal config reload must run on the main actor.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "terminal.reload_config",
                domain: .terminal,
                severity: .error,
                recovery: .retryable,
                message: "Terminal config reload must run on the main actor.",
                diagnosticCode: "terminal_config_reload_off_main_thread"
              )
            ))
        }
        return MainActor.assumeIsolated {
          _ = coordinator.reload(configuration: configuration)
          return .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config"))
        }
      }
    )
  }
}
```

Pass `terminalConfigActions` into `ActionRegistry.builtIns(...)`.

- [ ] **Step 8: Run command/coordinator tests**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/BuiltInActionCatalogTests
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoComponentTests/TerminalConfigReloadCoordinatorTests
```

Expected: pass. `terminal.reload_config` is registered and absent from default keymap bindings.

## Task 6: Diagnostics, Redaction, And Completion Evidence

**Files:**

- Modify: `Ibudo/TerminalConfigReloadCoordinator.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Create: `docs/specs/2026-06-16-ibudo-terminal-03-completion.md`
- Test: `IbudoTests/TerminalRuntime/TerminalRuntimeConfigReloadTests.swift`
- Test: `IbudoTests/TerminalConfigReloadCoordinatorTests.swift`

- [ ] **Step 1: Add failing redaction and diagnostics tests**

In `TerminalRuntimeConfigReloadTests`, assert reload trace attributes include fingerprint and layer names but not full config text:

```swift
func testReloadTraceDoesNotRecordFullConfigContents() {
  var events: [TerminalRuntimeTraceEvent] = []
  let registry = TerminalRuntimeRegistry(adapter: RecordingReloadingTerminalRuntimeAdapter()) {
    events.append($0)
  }
  let paneID = PaneContentID("pane-1")
  _ = registry.prepareLocalTerminal(.fixture(paneContentID: paneID))

  _ = registry.reloadConfiguration(
    EffectiveTerminalConfiguration(
      contents: "env = SECRET_TOKEN=value\nfont-size = 20\n",
      fingerprint: "fingerprint-20",
      layerNames: ["ibudo_toml", "runtime_overrides"]
    ),
    for: paneID,
    source: .explicitAction
  )

  let text = events.flatMap(\.attributes.values).joined(separator: " ")
  XCTAssertTrue(text.contains("fingerprint-20"))
  XCTAssertFalse(text.contains("SECRET_TOKEN"))
}
```

- [ ] **Step 2: Run diagnostics tests to verify they fail**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalRuntimeConfigReloadTests/testReloadTraceDoesNotRecordFullConfigContents
```

Expected: fail until trace attributes include config metadata.

- [ ] **Step 3: Extend trace event metadata safely**

Add optional config fields to `TerminalRuntimeTraceEvent`:

```swift
public var configFingerprint: String?
public var configLayerNames: [String]
public var reloadSource: TerminalConfigReloadSource?
```

In `attributes`, add only:

```swift
attributes["terminal_config_fingerprint"] = configFingerprint
attributes["terminal_config_layers"] = configLayerNames.joined(separator: ",")
attributes["terminal_config_reload_source"] = reloadSource?.rawValue
```

Do not include `EffectiveTerminalConfiguration.contents`.

- [ ] **Step 4: Record reload failure diagnostics**

When `TerminalConfigReloadCoordinator` sees failures, append one Activity Event with:

```text
category = terminal
event_type = terminal.config.reload
status = failed
diagnostic_code = terminal_config_runtime_rejected
```

When reload succeeds and at least one pane changed, append one Activity Event with:

```text
category = terminal
event_type = terminal.config.reload
status = succeeded
diagnostic_code = terminal_config_reload_succeeded
```

- [ ] **Step 5: Run focused terminal.03 unit gate**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoUnitTests/TerminalConfigSourcePresenceTests -only-testing:IbudoUnitTests/TerminalConfigSandwichRendererTests -only-testing:IbudoUnitTests/TerminalRuntimeConfigReloadTests -only-testing:IbudoUnitTests/BuiltInActionCatalogTests -only-testing:IbudoUnitTests/GhosttyTerminalRuntimeSPMTests
```

Expected: pass.

- [ ] **Step 6: Run focused terminal.03 component gate**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoComponentTests/TerminalConfigReloadCoordinatorTests -only-testing:IbudoComponentTests/TerminalRuntimeBootstrapTests
```

Expected: pass.

- [ ] **Step 7: Run non-visual integration gate**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-integration-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: pass. This is automated integration coverage only; do not add UI/visual assertions.

- [ ] **Step 8: Run full automated gates separately**

Run:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoUnitTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-unit-full-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-component-full-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoIntegrationTests -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-integration-full-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Expected: unit, component, and integration gates pass independently.

- [ ] **Step 9: Remove disposable derived data**

Run:

```sh
rm -rf /tmp/ibudo-terminal-03-unit-derived /tmp/ibudo-terminal-03-component-derived /tmp/ibudo-terminal-03-integration-derived /tmp/ibudo-terminal-03-unit-full-derived /tmp/ibudo-terminal-03-component-full-derived /tmp/ibudo-terminal-03-integration-full-derived
```

Expected: temporary build artifacts are removed. Do not remove unrelated `/tmp` paths.

- [ ] **Step 10: Write completion evidence**

Create `docs/specs/2026-06-16-ibudo-terminal-03-completion.md`:

```markdown
# Ibudo Terminal 03 Completion Evidence

Date: 2026-06-16

Task: `terminal.03` Terminal Config Sandwich

## Completed

- Added source-aware Ibudo TOML terminal profile override tracking.
- Added Ghostty-compatible terminal config sandwich rendering.
- Applied effective terminal config during local terminal launch.
- Added explicit in-place terminal config reload.
- Registered command-palette action `terminal.reload_config` without a default keymap binding.
- Added diagnostics and redacted runtime trace metadata for reload success/failure.

## Evidence

- Focused terminal.03 unit gate passed with `-enableCodeCoverage NO`.
- Focused terminal.03 component gate passed with `-enableCodeCoverage NO`.
- Non-visual integration gate passed with `-enableCodeCoverage NO`.
- Full unit, component, and integration gates passed independently with `-enableCodeCoverage NO`.

## Deferred

- UI/visual verification is user-owned.
- File watchers and hot reload remain later settings/keymap work.
- Default shortcut policy remains later settings/keymap and terminal key routing work.
```

- [ ] **Step 11: Update task completion tracker**

In `docs/specs/2026-06-02-ibudo-task-completion.md`, change `terminal.03` status to `Complete` and add evidence:

```text
`docs/specs/2026-06-16-ibudo-terminal-03-design.md`; `docs/plans/2026-06-16-ibudo-terminal-03.md`; `docs/specs/2026-06-16-ibudo-terminal-03-completion.md`
```

## Final Review Checklist

- [ ] `terminal.reload_config` exists in the action registry.
- [ ] `terminal.reload_config` is absent from `IbudoKeymap.defaults`.
- [ ] Ibudo TOML defaults do not silently override imported Ghostty config.
- [ ] Explicit Ibudo TOML terminal profile keys override imported Ghostty config.
- [ ] Runtime overrides are last.
- [ ] Config reload does not recreate terminal handles.
- [ ] Failed reload preserves previous live config.
- [ ] Diagnostics do not record full config text, full environment, terminal output, or secrets.
- [ ] No settings UI, watchers, shortcut recorder, terminal key handling, clipboard behavior, metadata, SSH, restore, or visual/UI testing was added.
