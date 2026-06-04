# Ibudo Command System 02 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add native key routing and shortcut resolution for Ibudo without adding visible command palette, settings, terminal, pane, Git, or shortcut-hint UI.

**Architecture:** Move neutral keymap contracts into `IbudoCore`, keep JSONC parsing in `IbudoStorage`, implement pure shortcut resolution and routing in `IbudoCommands`, and keep AppKit event monitoring in a thin shell/app bridge. Runtime behavior should be testable with synthetic contexts before any AppKit monitor is installed.

**Tech Stack:** Swift 6, XCTest, AppKit `NSEvent`, SwiftUI app launch, existing `IbudoCore`, `IbudoStorage`, `IbudoCommands`, and `IbudoAppShell` static library targets.

---

## Scope Notes

Do not commit during this plan unless the user explicitly asks. Use `git status --short` as the checkpoint step instead of commit steps.

This task does not implement visible command palette UI, settings UI, shortcut recorder UI, terminal runtime behavior, pane operations, Git operations, confirmation modal UI, global hotkeys, key sequences, browser routing, or Activity Log persistence.

## File Structure

Create:

- `IbudoCore/Keymaps/KeymapContracts.swift` — shared `IbudoKeymap`, `KeymapBinding`, `KeymapContext`, `Shortcut`, and `KeymapBindingValue` contracts.
- `IbudoCommands/ShortcutResolution.swift` — resolved shortcut values, effective shortcut map building, registry-backed keymap validation, and diagnostics.
- `IbudoCommands/ShortcutContextGraph.swift` — context overlap rules and conflict detection.
- `IbudoCommands/ShortcutRouter.swift` — pure route context, route decisions, route owners, and action dispatch request selection.
- `IbudoCommands/ModifierHintState.swift` — pure Cmd/Ctrl hold state for future shortcut hints.
- `IbudoAppShell/Commands/ShortcutEventAdapter.swift` — AppKit event normalization and first-responder text/IME inspection helpers.
- `IbudoAppShell/Commands/AppShortcutMonitor.swift` — idempotent local key monitor that delegates to a routing closure.
- `Ibudo/CommandRoutingLaunchBootstrap.swift` — app assembly for registry, effective keymap, dispatcher, and window monitor installation.
- `IbudoTests/Core/KeymapContractTests.swift`
- `IbudoTests/Commands/EffectiveShortcutMapTests.swift`
- `IbudoTests/Commands/ShortcutContextGraphTests.swift`
- `IbudoTests/Commands/ShortcutRouterTests.swift`
- `IbudoTests/Commands/ModifierHintStateTests.swift`
- `IbudoTests/AppShellShortcutEventAdapterTests.swift`
- `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

Modify:

- `IbudoStorage/Configuration/IbudoKeymap.swift` — remove moved shared type definitions and keep only storage-owned defaults.
- `IbudoStorage/Configuration/IbudoKeymapLoader.swift` — import/use the moved core keymap contracts without behavior changes.
- `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift` — import `IbudoCore` because it renders `IbudoKeymap`, `KeymapContext`, and `KeymapBindingValue`.
- `Ibudo/ConfigurationLaunchBootstrap.swift` — return `ConfigurationBootstrapResult?` while preserving existing logging.
- `Ibudo/IbudoApp.swift` — assemble command routing from the configuration result and install it when the main window resolves.
- `IbudoTests/Commands/CommandBoundaryTests.swift` — keep `IbudoCommands` imports limited to `Foundation` and `IbudoCore`.
- `Ibudo.xcodeproj/project.pbxproj` — add new source/test file references and target membership. Add `IbudoCommands` as a dependency/framework of `IbudoAppShell` because the shell event adapter and monitor import command routing contracts.
- `docs/specs/2026-06-03-ibudo-command-system-02-design.md` — update only if implementation evidence requires a narrow correction.

---

### Task 1: Move Shared Keymap Contracts To Core

**Files:**

- Create: `IbudoCore/Keymaps/KeymapContracts.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Core/KeymapContractTests.swift`

- [ ] **Step 1: Write the failing core contract tests**

Create `IbudoTests/Core/KeymapContractTests.swift`:

```swift
import IbudoCore
import XCTest

final class KeymapContractTests: XCTestCase {
  func testKeymapContextsStayStable() {
    XCTAssertEqual(
      KeymapContext.allCases.map(\.rawValue),
      [
        "Workspace",
        "WorkspaceTab",
        "TerminalPane",
        "SshPane",
        "FilePreviewPane",
        "ChangesPane",
        "GitPanel",
        "FileTreePanel",
        "SnippetsPanel",
        "Composer",
        "Settings",
        "CommandPalette"
      ])
  }

  func testShortcutNormalizesToLowercase() {
    XCTAssertEqual(Shortcut("CMD-Shift-P").normalized, "cmd-shift-p")
  }

  func testDisabledBindingHasNoActionIDOrPayload() {
    let value = KeymapBindingValue.disabled

    XCTAssertNil(value.actionID)
    XCTAssertEqual(value.payload, [:])
  }

  func testActionBindingExposesActionIDAndPayload() {
    let value = KeymapBindingValue.action(
      "git.discard_selected",
      payload: ["target": .string("selection")]
    )

    XCTAssertEqual(value.actionID, "git.discard_selected")
    XCTAssertEqual(value.payload, ["target": .string("selection")])
  }
}
```

- [ ] **Step 2: Add the test file to `IbudoTests` target**

Add a `PBXFileReference` for `Core/KeymapContractTests.swift`, a `PBXBuildFile`, include it in the `IbudoTests` group, and add it to the `IbudoTests` sources build phase.

Use the existing `CoreContractTests.swift` and `ModuleBoundaryDescriptorTests.swift` entries as the exact pattern.

- [ ] **Step 3: Run the failing test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/KeymapContractTests
```

Expected: fail because `KeymapContext`, `Shortcut`, `KeymapBindingValue`, and `IbudoKeymap` are not in `IbudoCore`.

- [ ] **Step 4: Create core keymap contracts**

Create `IbudoCore/Keymaps/KeymapContracts.swift`:

```swift
public struct IbudoKeymap: Equatable, Sendable {
  public var bindings: [KeymapBinding]

  public init(bindings: [KeymapBinding]) {
    self.bindings = bindings
  }
}

public struct KeymapBinding: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let value: KeymapBindingValue

  public init(context: KeymapContext, shortcut: Shortcut, value: KeymapBindingValue) {
    self.context = context
    self.shortcut = shortcut
    self.value = value
  }
}

public enum KeymapContext: String, CaseIterable, Sendable {
  case workspace = "Workspace"
  case workspaceTab = "WorkspaceTab"
  case terminalPane = "TerminalPane"
  case sshPane = "SshPane"
  case filePreviewPane = "FilePreviewPane"
  case changesPane = "ChangesPane"
  case gitPanel = "GitPanel"
  case fileTreePanel = "FileTreePanel"
  case snippetsPanel = "SnippetsPanel"
  case composer = "Composer"
  case settings = "Settings"
  case commandPalette = "CommandPalette"
}

public struct Shortcut: Equatable, Hashable, Sendable {
  public let normalized: String

  public init(_ rawValue: String) {
    normalized = rawValue.lowercased()
  }
}

public enum KeymapBindingValue: Equatable, Sendable {
  case disabled
  case action(ActionID, payload: [String: ActionPayload])

  public var actionID: ActionID? {
    switch self {
    case .disabled:
      nil
    case .action(let actionID, _):
      actionID
    }
  }

  public var payload: [String: ActionPayload] {
    switch self {
    case .disabled:
      [:]
    case .action(_, let payload):
      payload
    }
  }
}
```

- [ ] **Step 5: Add `KeymapContracts.swift` to `IbudoCore` target**

Add a `PBXFileReference` under the `IbudoCore` group and a `PBXBuildFile` in the `IbudoCore` sources build phase.

Use the existing `ActionContracts.swift in Sources` and `DiagnosticsContracts.swift in Sources` entries as the exact pattern.

- [ ] **Step 6: Reduce storage keymap file to defaults**

Replace `IbudoStorage/Configuration/IbudoKeymap.swift` with:

```swift
import IbudoCore

public extension IbudoKeymap {
  static let defaults = IbudoKeymap(bindings: [
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-p"), value: .action("command_palette.open", payload: [:])),
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-,"), value: .action("settings.open", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-d"), value: .action("pane.split_right", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-shift-d"), value: .action("pane.split_down", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-k"), value: .action("terminal.clear", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-w"), value: .action("pane.close", payload: [:])),
    KeymapBinding(context: .gitPanel, shortcut: Shortcut("cmd-enter"), value: .action("git.commit", payload: [:])),
    KeymapBinding(
      context: .gitPanel,
      shortcut: Shortcut("backspace"),
      value: .action("git.discard_selected", payload: ["target": .string("selection")])
    )
  ])
}

public struct IbudoKeymapLoadResult: Equatable, Sendable {
  public let keymap: IbudoKeymap
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]

  public init(
    keymap: IbudoKeymap,
    state: ConfigurationLoadState,
    diagnostics: [ConfigurationDiagnostic]
  ) {
    self.keymap = keymap
    self.state = state
    self.diagnostics = diagnostics
  }
}
```

- [ ] **Step 7: Update imports in storage files**

Ensure these files import `IbudoCore` and compile without local keymap type definitions:

```swift
import Foundation
import IbudoCore
```

Affected files:

- `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
- `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- `IbudoStorage/Configuration/ConfigurationBootstrapper.swift`

- [ ] **Step 8: Run focused core and keymap tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/KeymapContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests
```

Expected: pass.

- [ ] **Step 9: Check working tree**

Run:

```bash
git status --short
```

Expected: modified core/storage/project files and new `KeymapContractTests.swift`. No commit.

---

### Task 2: Build Registry-Backed Effective Shortcut Map

**Files:**

- Create: `IbudoCommands/ShortcutResolution.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/EffectiveShortcutMapTests.swift`

- [ ] **Step 1: Write failing effective map tests**

Create `IbudoTests/Commands/EffectiveShortcutMapTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

final class EffectiveShortcutMapTests: XCTestCase {
  func testDefaultKeymapValidatesAgainstBuiltInRegistry() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertTrue(result.diagnostics.isEmpty)
    XCTAssertNotNil(result.map.binding(for: Shortcut("cmd-p"), in: [.workspace]))
  }

  func testUnknownActionIDRejectsBinding() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-y"), value: .action("missing.action", payload: [:]))
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    XCTAssertNil(result.map.binding(for: Shortcut("cmd-y"), in: [.workspace]))
    XCTAssertEqual(result.diagnostics, [
      .unknownActionID(actionID: "missing.action", context: .workspace, shortcut: Shortcut("cmd-y"))
    ])
  }

  func testInvalidPayloadRejectsBinding() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .gitPanel,
        shortcut: Shortcut("backspace"),
        value: .action("git.discard_selected", payload: ["target": .bool(true)])
      )
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    XCTAssertNil(result.map.binding(for: Shortcut("backspace"), in: [.gitPanel]))
    XCTAssertEqual(result.diagnostics.count, 1)
    XCTAssertEqual(result.diagnostics.first?.actionID, "git.discard_selected")
  }

  func testDeprecatedAliasResolvesToCanonicalActionID() throws {
    let descriptor = ActionDescriptor(
      id: "test.run",
      title: "Run Test",
      category: .system,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _ in .available },
      handler: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
    let registry = try ActionRegistry(
      descriptors: [descriptor],
      deprecatedAliases: ["test.old_run": "test.run"]
    )
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-r"), value: .action("test.old_run", payload: [:]))
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: registry)
    let binding = result.map.binding(for: Shortcut("cmd-r"), in: [.workspace])

    XCTAssertEqual(binding?.actionID, "test.run")
    XCTAssertEqual(result.diagnostics, [
      .deprecatedAlias(alias: "test.old_run", canonicalID: "test.run", context: .workspace, shortcut: Shortcut("cmd-r"))
    ])
  }

  func testDisabledBindingDoesNotClaimShortcut() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-k"), value: .disabled)
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    XCTAssertNil(result.map.binding(for: Shortcut("cmd-k"), in: [.terminalPane, .workspaceTab, .workspace]))
    XCTAssertTrue(result.diagnostics.isEmpty)
  }
}
```

- [ ] **Step 2: Add test and source files to project**

Add `EffectiveShortcutMapTests.swift` to the `IbudoTests` group and test sources.

Add `ShortcutResolution.swift` to the `IbudoCommands` group and `IbudoCommands` sources.

- [ ] **Step 3: Run failing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: fail because `EffectiveShortcutMap` and `ShortcutResolutionDiagnostic` do not exist.

- [ ] **Step 4: Implement shortcut resolution**

Create `IbudoCommands/ShortcutResolution.swift`:

```swift
import Foundation
import IbudoCore

public struct ResolvedShortcut: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let actionID: ActionID
  public let payload: [String: ActionPayload]

  public init(
    context: KeymapContext,
    shortcut: Shortcut,
    actionID: ActionID,
    payload: [String: ActionPayload]
  ) {
    self.context = context
    self.shortcut = shortcut
    self.actionID = actionID
    self.payload = payload
  }

  public var request: ActionRequest {
    ActionRequest(id: actionID, payload: payload)
  }
}

public enum ShortcutResolutionDiagnostic: Equatable, Sendable {
  case unknownActionID(actionID: ActionID, context: KeymapContext, shortcut: Shortcut)
  case invalidPayload(actionID: ActionID, context: KeymapContext, shortcut: Shortcut, message: String)
  case deprecatedAlias(alias: ActionID, canonicalID: ActionID, context: KeymapContext, shortcut: Shortcut)

  public var actionID: ActionID {
    switch self {
    case .unknownActionID(let actionID, _, _),
         .invalidPayload(let actionID, _, _, _):
      actionID
    case .deprecatedAlias(_, let canonicalID, _, _):
      canonicalID
    }
  }
}

public struct EffectiveShortcutMapBuildResult: Equatable, Sendable {
  public let map: EffectiveShortcutMap
  public let diagnostics: [ShortcutResolutionDiagnostic]

  public init(map: EffectiveShortcutMap, diagnostics: [ShortcutResolutionDiagnostic]) {
    self.map = map
    self.diagnostics = diagnostics
  }
}

public struct EffectiveShortcutMap: Equatable, Sendable {
  private let bindings: [ResolvedShortcut]

  public init(bindings: [ResolvedShortcut]) {
    self.bindings = bindings
  }

  public static func build(
    keymap: IbudoKeymap,
    registry: ActionRegistry
  ) -> EffectiveShortcutMapBuildResult {
    var resolved: [ResolvedShortcut] = []
    var diagnostics: [ShortcutResolutionDiagnostic] = []

    for binding in keymap.bindings {
      guard let actionID = binding.value.actionID else {
        continue
      }

      let canonicalID = registry.canonicalID(for: actionID)
      if canonicalID != actionID {
        diagnostics.append(.deprecatedAlias(
          alias: actionID,
          canonicalID: canonicalID,
          context: binding.context,
          shortcut: binding.shortcut
        ))
      }

      let request = ActionRequest(id: canonicalID, payload: binding.value.payload)
      switch registry.validate(request) {
      case .valid:
        resolved.append(ResolvedShortcut(
          context: binding.context,
          shortcut: binding.shortcut,
          actionID: canonicalID,
          payload: binding.value.payload
        ))
      case .invalid(.unknownActionID):
        diagnostics.append(.unknownActionID(
          actionID: actionID,
          context: binding.context,
          shortcut: binding.shortcut
        ))
      case .invalid(let failure):
        diagnostics.append(.invalidPayload(
          actionID: canonicalID,
          context: binding.context,
          shortcut: binding.shortcut,
          message: Self.invalidPayloadMessage(failure)
        ))
      }
    }

    return EffectiveShortcutMapBuildResult(
      map: EffectiveShortcutMap(bindings: resolved),
      diagnostics: diagnostics
    )
  }

  public func allBindings() -> [ResolvedShortcut] {
    bindings
  }

  public func binding(for shortcut: Shortcut, in contexts: [KeymapContext]) -> ResolvedShortcut? {
    for context in contexts {
      if let binding = bindings.last(where: { $0.shortcut == shortcut && $0.context == context }) {
        return binding
      }
    }
    return nil
  }

  private static func invalidPayloadMessage(_ failure: ActionRequestValidationFailure) -> String {
    switch failure {
    case .unknownActionID(let actionID):
      "Unknown action: \(actionID.rawValue)"
    case .unknownPayloadKey(let actionID, let key):
      "Invalid payload for action: \(actionID.rawValue); unknown payload key: \(key)"
    case .wrongPayloadType(let actionID, let key, let expected):
      "Invalid payload for action: \(actionID.rawValue); expected \(expected) for payload key: \(key)"
    case .missingRequiredPayload(let actionID, let key):
      "Invalid payload for action: \(actionID.rawValue); missing required payload key: \(key)"
    }
  }
}
```

- [ ] **Step 5: Run effective map tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: pass.

- [ ] **Step 6: Run command boundary tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: pass. `IbudoCommands` must import only `Foundation` and `IbudoCore`.

---

### Task 3: Add Context Overlap And Conflict Detection

**Files:**

- Create: `IbudoCommands/ShortcutContextGraph.swift`
- Modify: `IbudoCommands/ShortcutResolution.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/ShortcutContextGraphTests.swift`

- [ ] **Step 1: Write failing context graph tests**

Create `IbudoTests/Commands/ShortcutContextGraphTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

final class ShortcutContextGraphTests: XCTestCase {
  func testWorkspaceOverlapsEveryContext() {
    for context in KeymapContext.allCases {
      XCTAssertTrue(ShortcutContextGraph.dayOne.overlaps(.workspace, context), "Workspace should overlap \(context)")
    }
  }

  func testTerminalAndGitPanelDoNotOverlapDirectly() {
    XCTAssertFalse(ShortcutContextGraph.dayOne.overlaps(.terminalPane, .gitPanel))
  }

  func testSameShortcutInNonOverlappingContextsIsValid() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-j"), value: .action("terminal.clear", payload: [:])),
      KeymapBinding(context: .gitPanel, shortcut: Shortcut("cmd-j"), value: .action("git.commit", payload: [:]))
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    XCTAssertTrue(result.conflictDiagnostics.isEmpty)
  }

  func testSameShortcutInOverlappingContextsReportsConflict() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-p"), value: .action("command_palette.open", payload: [:])),
      KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-p"), value: .action("terminal.clear", payload: [:]))
    ])

    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    XCTAssertEqual(result.conflictDiagnostics, [
      .conflict(
        shortcut: Shortcut("cmd-p"),
        leftContext: .workspace,
        rightContext: .terminalPane,
        leftActionID: "command_palette.open",
        rightActionID: "terminal.clear"
      )
    ])
  }
}
```

- [ ] **Step 2: Add project membership**

Add `ShortcutContextGraph.swift` to `IbudoCommands` sources.

Add `ShortcutContextGraphTests.swift` to `IbudoTests` sources.

- [ ] **Step 3: Run failing context tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ShortcutContextGraphTests
```

Expected: fail because context graph and conflict diagnostics do not exist.

- [ ] **Step 4: Implement context graph and conflict diagnostics**

Create `IbudoCommands/ShortcutContextGraph.swift`:

```swift
import Foundation
import IbudoCore

public struct ShortcutContextGraph: Equatable, Sendable {
  public static let dayOne = ShortcutContextGraph()

  public init() {}

  public func overlaps(_ left: KeymapContext, _ right: KeymapContext) -> Bool {
    if left == right { return true }
    if left == .workspace || right == .workspace { return true }
    if left == .workspaceTab || right == .workspaceTab { return true }
    return false
  }
}

public enum ShortcutConflictDiagnostic: Equatable, Sendable {
  case conflict(
    shortcut: Shortcut,
    leftContext: KeymapContext,
    rightContext: KeymapContext,
    leftActionID: ActionID,
    rightActionID: ActionID
  )
}
```

Modify `EffectiveShortcutMapBuildResult` in `IbudoCommands/ShortcutResolution.swift`:

```swift
public struct EffectiveShortcutMapBuildResult: Equatable, Sendable {
  public let map: EffectiveShortcutMap
  public let diagnostics: [ShortcutResolutionDiagnostic]
  public let conflictDiagnostics: [ShortcutConflictDiagnostic]

  public init(
    map: EffectiveShortcutMap,
    diagnostics: [ShortcutResolutionDiagnostic],
    conflictDiagnostics: [ShortcutConflictDiagnostic]
  ) {
    self.map = map
    self.diagnostics = diagnostics
    self.conflictDiagnostics = conflictDiagnostics
  }
}
```

Add conflict detection inside `EffectiveShortcutMap.build` before returning:

```swift
let conflictDiagnostics = Self.conflicts(in: resolved, graph: .dayOne)
let conflictedBindings = Set(conflictDiagnostics.flatMap { diagnostic -> [ConflictKey] in
  switch diagnostic {
  case .conflict(let shortcut, let leftContext, let rightContext, _, _):
    return [
      ConflictKey(context: leftContext, shortcut: shortcut),
      ConflictKey(context: rightContext, shortcut: shortcut)
    ]
  }
})
let installable = resolved.filter {
  !conflictedBindings.contains(ConflictKey(context: $0.context, shortcut: $0.shortcut))
}

return EffectiveShortcutMapBuildResult(
  map: EffectiveShortcutMap(bindings: installable),
  diagnostics: diagnostics,
  conflictDiagnostics: conflictDiagnostics
)
```

Add helpers in the same file:

```swift
private struct ConflictKey: Hashable {
  let context: KeymapContext
  let shortcut: Shortcut
}

private static func conflicts(
  in bindings: [ResolvedShortcut],
  graph: ShortcutContextGraph
) -> [ShortcutConflictDiagnostic] {
  var diagnostics: [ShortcutConflictDiagnostic] = []

  for leftIndex in bindings.indices {
    for rightIndex in bindings.indices where rightIndex > leftIndex {
      let left = bindings[leftIndex]
      let right = bindings[rightIndex]
      guard left.shortcut == right.shortcut else { continue }
      guard graph.overlaps(left.context, right.context) else { continue }
      diagnostics.append(.conflict(
        shortcut: left.shortcut,
        leftContext: left.context,
        rightContext: right.context,
        leftActionID: left.actionID,
        rightActionID: right.actionID
      ))
    }
  }

  return diagnostics
}
```

- [ ] **Step 5: Update Task 2 tests for new initializer**

Update `EffectiveShortcutMapTests` assertions to check `result.conflictDiagnostics.isEmpty` for valid cases.

- [ ] **Step 6: Run context and effective map tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ShortcutContextGraphTests -only-testing:IbudoTests/EffectiveShortcutMapTests
```

Expected: pass.

---

### Task 4: Implement Pure Shortcut Router

**Files:**

- Create: `IbudoCommands/ShortcutRouter.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/ShortcutRouterTests.swift`

- [ ] **Step 1: Write failing router tests**

Create `IbudoTests/Commands/ShortcutRouterTests.swift`:

```swift
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

final class ShortcutRouterTests: XCTestCase {
  func testWorkspaceShortcutCanClaimFromTerminalFocus() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)
    let decision = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      context: .terminalFocused
    )

    XCTAssertEqual(
      decision,
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    )
  }

  func testTerminalShortcutClaimsOnlyWhenTerminalContextIsFocused() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false), context: .terminalFocused),
      .dispatch(ActionRequest(id: "terminal.clear"), ActionContextSnapshot())
    )
    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false), context: .workspaceOnly),
      .appKitPassthrough
    )
  }

  func testUnboundTerminalKeyPassesThroughToTerminal() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("ctrl-l"), isTextInput: false), context: .terminalFocused),
      .terminalPassthrough
    )
  }

  func testNativeInputKeepsTextEditingKeys() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("left"), isTextInput: false), context: .nativeInputFocused),
      .nativeInputPassthrough
    )
  }

  func testMarkedTextPreventsAccidentalAppRouting() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false), context: .markedTextInTerminal),
      .nativeInputPassthrough
    )
  }

  func testModalStateOutranksAppActionRouting() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false), context: .modalOpen),
      .handled(.modal)
    )
  }

  func testPaletteStateHandlesPaletteNavigation() throws {
    let router = ShortcutRouter(map: EffectiveShortcutMap.build(keymap: .defaults, registry: try ActionRegistry.builtIns()).map)

    XCTAssertEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("down"), isTextInput: false), context: .paletteOpen),
      .handled(.commandPalette)
    )
  }
}

private extension ShortcutRouteContext {
  static let workspaceOnly = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )

  static let terminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let nativeInputFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let markedTextInTerminal = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    firstResponderHasMarkedText: true,
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  static let modalOpen = ShortcutRouteContext(
    activeContexts: [.workspace],
    modalState: .active,
    actionContext: ActionContextSnapshot()
  )

  static let paletteOpen = ShortcutRouteContext(
    activeContexts: [.commandPalette, .workspace],
    commandPaletteOpen: true,
    actionContext: ActionContextSnapshot()
  )
}
```

- [ ] **Step 2: Add project membership**

Add `ShortcutRouter.swift` to `IbudoCommands` sources.

Add `ShortcutRouterTests.swift` to `IbudoTests` sources.

- [ ] **Step 3: Run failing router tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ShortcutRouterTests
```

Expected: fail because router types do not exist.

- [ ] **Step 4: Implement pure router**

Create `IbudoCommands/ShortcutRouter.swift`:

```swift
import Foundation
import IbudoCore

public struct ShortcutKeyEvent: Equatable, Sendable {
  public let shortcut: Shortcut
  public let isTextInput: Bool

  public init(shortcut: Shortcut, isTextInput: Bool) {
    self.shortcut = shortcut
    self.isTextInput = isTextInput
  }
}

public enum ShortcutModalState: Equatable, Sendable {
  case inactive
  case active
}

public enum ShortcutRouteOwner: Equatable, Sendable {
  case shortcutRecorder
  case modal
  case commandPalette
  case composer
}

public struct ShortcutRouteContext: Equatable, Sendable {
  public let activeContexts: [KeymapContext]
  public let shortcutRecorderActive: Bool
  public let modalState: ShortcutModalState
  public let commandPaletteOpen: Bool
  public let composerFocused: Bool
  public let nativeTextInputFocused: Bool
  public let firstResponderHasMarkedText: Bool
  public let terminalFocused: Bool
  public let actionContext: ActionContextSnapshot

  public init(
    activeContexts: [KeymapContext],
    shortcutRecorderActive: Bool = false,
    modalState: ShortcutModalState = .inactive,
    commandPaletteOpen: Bool = false,
    composerFocused: Bool = false,
    nativeTextInputFocused: Bool = false,
    firstResponderHasMarkedText: Bool = false,
    terminalFocused: Bool = false,
    actionContext: ActionContextSnapshot
  ) {
    self.activeContexts = activeContexts
    self.shortcutRecorderActive = shortcutRecorderActive
    self.modalState = modalState
    self.commandPaletteOpen = commandPaletteOpen
    self.composerFocused = composerFocused
    self.nativeTextInputFocused = nativeTextInputFocused
    self.firstResponderHasMarkedText = firstResponderHasMarkedText
    self.terminalFocused = terminalFocused
    self.actionContext = actionContext
  }
}

public enum ShortcutRouteDecision: Equatable, Sendable {
  case handled(ShortcutRouteOwner)
  case dispatch(ActionRequest, ActionContextSnapshot)
  case terminalPassthrough
  case nativeInputPassthrough
  case appKitPassthrough
}

public struct ShortcutRouter: Sendable {
  private let map: EffectiveShortcutMap

  public init(map: EffectiveShortcutMap) {
    self.map = map
  }

  public func route(
    _ event: ShortcutKeyEvent,
    context: ShortcutRouteContext
  ) -> ShortcutRouteDecision {
    if context.shortcutRecorderActive {
      return .handled(.shortcutRecorder)
    }

    if context.modalState == .active {
      return .handled(.modal)
    }

    if context.commandPaletteOpen {
      if Self.commandPaletteHandledShortcuts.contains(event.shortcut) {
        return .handled(.commandPalette)
      }
      return .nativeInputPassthrough
    }

    if context.composerFocused && Self.composerHandledShortcuts.contains(event.shortcut) {
      return .handled(.composer)
    }

    if context.firstResponderHasMarkedText {
      return .nativeInputPassthrough
    }

    if context.nativeTextInputFocused && Self.nativeInputOwnedShortcuts.contains(event.shortcut) {
      return .nativeInputPassthrough
    }

    if let binding = map.binding(for: event.shortcut, in: context.activeContexts) {
      return .dispatch(binding.request, context.actionContext)
    }

    if context.terminalFocused {
      return .terminalPassthrough
    }

    return .appKitPassthrough
  }

  private static let commandPaletteHandledShortcuts: Set<Shortcut> = [
    Shortcut("up"),
    Shortcut("down"),
    Shortcut("return"),
    Shortcut("enter"),
    Shortcut("escape")
  ]

  private static let composerHandledShortcuts: Set<Shortcut> = [
    Shortcut("cmd-enter"),
    Shortcut("escape")
  ]

  private static let nativeInputOwnedShortcuts: Set<Shortcut> = [
    Shortcut("left"),
    Shortcut("right"),
    Shortcut("up"),
    Shortcut("down"),
    Shortcut("return"),
    Shortcut("enter"),
    Shortcut("tab"),
    Shortcut("escape"),
    Shortcut("cmd-a"),
    Shortcut("cmd-c"),
    Shortcut("cmd-v"),
    Shortcut("cmd-x"),
    Shortcut("cmd-z"),
    Shortcut("cmd-shift-z")
  ]
}
```

- [ ] **Step 5: Run router tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ShortcutRouterTests
```

Expected: pass.

---

### Task 5: Add Modifier Hint State Model

**Files:**

- Create: `IbudoCommands/ModifierHintState.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Commands/ModifierHintStateTests.swift`

- [ ] **Step 1: Write failing hint state tests**

Create `IbudoTests/Commands/ModifierHintStateTests.swift`:

```swift
import IbudoCommands
import XCTest

final class ModifierHintStateTests: XCTestCase {
  func testCommandHoldStartsHiddenAndShowsAfterDelay() {
    var state = ModifierHintState()

    state.update(flags: [.command], elapsedSinceHoldStart: 0.1)
    XCTAssertFalse(state.showHints)

    state.update(flags: [.command], elapsedSinceHoldStart: 0.5)
    XCTAssertTrue(state.showHints)
  }

  func testReleasingCommandAndControlHidesHints() {
    var state = ModifierHintState()

    state.update(flags: [.command], elapsedSinceHoldStart: 0.5)
    state.update(flags: [], elapsedSinceHoldStart: 0)

    XCTAssertFalse(state.showHints)
  }

  func testModalStateSuppressesHints() {
    var state = ModifierHintState()

    state.update(flags: [.control], elapsedSinceHoldStart: 0.5, routeBlocked: true)

    XCTAssertFalse(state.showHints)
  }
}
```

- [ ] **Step 2: Add project membership**

Add `ModifierHintState.swift` to `IbudoCommands` sources.

Add `ModifierHintStateTests.swift` to `IbudoTests` sources.

- [ ] **Step 3: Run failing hint tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ModifierHintStateTests
```

Expected: fail because `ModifierHintState` does not exist.

- [ ] **Step 4: Implement pure modifier hint state**

Create `IbudoCommands/ModifierHintState.swift`:

```swift
import Foundation

public struct ModifierHintFlags: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let command = ModifierHintFlags(rawValue: 1 << 0)
  public static let control = ModifierHintFlags(rawValue: 1 << 1)
  public static let shift = ModifierHintFlags(rawValue: 1 << 2)
  public static let option = ModifierHintFlags(rawValue: 1 << 3)
}

public struct ModifierHintState: Equatable, Sendable {
  public static let defaultDelay: TimeInterval = 0.5

  public private(set) var flags: ModifierHintFlags = []
  public private(set) var showHints = false

  public init() {}

  public mutating func update(
    flags: ModifierHintFlags,
    elapsedSinceHoldStart: TimeInterval,
    routeBlocked: Bool = false
  ) {
    self.flags = flags
    guard !routeBlocked else {
      showHints = false
      return
    }

    let holdingHintModifier = flags.contains(.command) || flags.contains(.control)
    showHints = holdingHintModifier && elapsedSinceHoldStart >= Self.defaultDelay
  }
}
```

- [ ] **Step 5: Run hint tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ModifierHintStateTests
```

Expected: pass.

---

### Task 6: Add AppKit Event Adapter And Monitor

**Files:**

- Create: `IbudoAppShell/Commands/ShortcutEventAdapter.swift`
- Create: `IbudoAppShell/Commands/AppShortcutMonitor.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/AppShellShortcutEventAdapterTests.swift`

- [ ] **Step 1: Write failing adapter tests**

Create `IbudoTests/AppShellShortcutEventAdapterTests.swift`:

```swift
import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import XCTest

final class AppShellShortcutEventAdapterTests: XCTestCase {
  func testCommandPNormalizesToShortcut() throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [.command],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "p",
      charactersIgnoringModifiers: "p",
      isARepeat: false,
      keyCode: 35
    ))

    XCTAssertEqual(ShortcutEventAdapter.keyEvent(from: event), ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false))
  }

  func testArrowNormalizesFromKeyCode() throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 123
    ))

    XCTAssertEqual(ShortcutEventAdapter.keyEvent(from: event), ShortcutKeyEvent(shortcut: Shortcut("left"), isTextInput: false))
  }

  func testTextInputDetectionIsTrueForPlainPrintableCharacters() throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "a",
      charactersIgnoringModifiers: "a",
      isARepeat: false,
      keyCode: 0
    ))

    XCTAssertEqual(ShortcutEventAdapter.keyEvent(from: event), ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true))
  }
}
```

- [ ] **Step 2: Add project membership**

Add both app-shell files to the `IbudoAppShell` group and sources.

Add `AppShellShortcutEventAdapterTests.swift` to `IbudoTests` sources.

Because `ShortcutEventAdapter` and `AppShortcutMonitor` import `IbudoCommands`, add `libIbudoCommands.a` to the `IbudoAppShell` target dependency and framework sections.

- [ ] **Step 3: Run failing adapter tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellShortcutEventAdapterTests
```

Expected: fail because adapter types do not exist.

- [ ] **Step 4: Implement AppKit adapter**

Create `IbudoAppShell/Commands/ShortcutEventAdapter.swift`:

```swift
import AppKit
import IbudoCommands
import IbudoCore

public enum ShortcutEventAdapter {
  public static func keyEvent(from event: NSEvent) -> ShortcutKeyEvent? {
    guard event.type == .keyDown else { return nil }
    guard let key = keyName(from: event) else { return nil }
    let modifiers = modifierNames(from: event.modifierFlags)
    let shortcut = Shortcut((modifiers + [key]).joined(separator: "-"))
    return ShortcutKeyEvent(shortcut: shortcut, isTextInput: isPlainTextInput(event))
  }

  public static func responderHasMarkedText(_ responder: NSResponder?) -> Bool {
    guard let responder else { return false }
    if let client = responder as? NSTextInputClient {
      return client.hasMarkedText()
    }
    if let textField = responder as? NSTextField,
       let editor = textField.currentEditor() as? NSTextView {
      return editor.hasMarkedText()
    }
    return false
  }

  private static func modifierNames(from flags: NSEvent.ModifierFlags) -> [String] {
    let normalized = flags.intersection(.deviceIndependentFlagsMask)
    var names: [String] = []
    if normalized.contains(.command) { names.append("cmd") }
    if normalized.contains(.control) { names.append("ctrl") }
    if normalized.contains(.option) { names.append("option") }
    if normalized.contains(.shift) { names.append("shift") }
    return names
  }

  private static func keyName(from event: NSEvent) -> String? {
    switch event.keyCode {
    case 36, 76:
      return "return"
    case 48:
      return "tab"
    case 51:
      return "backspace"
    case 53:
      return "escape"
    case 123:
      return "left"
    case 124:
      return "right"
    case 125:
      return "down"
    case 126:
      return "up"
    default:
      let characters = event.charactersIgnoringModifiers ?? event.characters ?? ""
      guard characters.count == 1 else { return nil }
      return characters.lowercased()
    }
  }

  private static func isPlainTextInput(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.subtracting([.shift]).isEmpty else { return false }
    let characters = event.characters ?? ""
    guard characters.count == 1 else { return false }
    return characters.unicodeScalars.allSatisfy { scalar in
      scalar.value >= 32 && scalar.value != 127
    }
  }
}
```

- [ ] **Step 5: Implement idempotent monitor**

Create `IbudoAppShell/Commands/AppShortcutMonitor.swift`:

```swift
import AppKit
import IbudoCommands

@MainActor
public final class AppShortcutMonitor {
  private var keyMonitor: Any?
  private let route: (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision

  public init(route: @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision) {
    self.route = route
  }

  public var isInstalled: Bool {
    keyMonitor != nil
  }

  public func install() {
    guard keyMonitor == nil else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let keyEvent = ShortcutEventAdapter.keyEvent(from: event) else {
        return event
      }

      switch self.route(event, keyEvent) {
      case .handled, .dispatch:
        return nil
      case .terminalPassthrough, .nativeInputPassthrough, .appKitPassthrough:
        return event
      }
    }
  }

  public func uninstall() {
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
    }
    keyMonitor = nil
  }
}
```

- [ ] **Step 6: Run adapter tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/AppShellShortcutEventAdapterTests
```

Expected: pass.

---

### Task 7: Add Launch Routing Assembly

**Files:**

- Create: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/ConfigurationLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing launch routing tests**

Create `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`:

```swift
@testable import Ibudo
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

final class CommandRoutingLaunchBootstrapTests: XCTestCase {
  func testBuildsRuntimeFromValidConfiguration() throws {
    let result = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )

    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: result)

    XCTAssertNotNil(runtime.router)
    XCTAssertTrue(runtime.diagnostics.isEmpty)
  }

  func testRuntimeReportsInvalidShortcutDiagnostics() throws {
    let result = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-y"), value: .action("missing.action", payload: [:]))
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: result)

    XCTAssertEqual(runtime.diagnostics.count, 1)
    XCTAssertEqual(
      runtime.router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-y"), isTextInput: false), context: .workspace),
      .appKitPassthrough
    )
  }
}

private extension ShortcutRouteContext {
  static let workspace = ShortcutRouteContext(activeContexts: [.workspace], actionContext: ActionContextSnapshot())
}
```

- [ ] **Step 2: Add project membership**

Add `CommandRoutingLaunchBootstrap.swift` to the app executable group and app sources.

Add `CommandRoutingLaunchBootstrapTests.swift` to test sources.

- [ ] **Step 3: Run failing launch tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: fail because command routing launch bootstrap does not exist and configuration bootstrap does not return a result.

- [ ] **Step 4: Return configuration bootstrap result**

Modify `Ibudo/ConfigurationLaunchBootstrap.swift` signatures:

```swift
@discardableResult
static func bootstrap(
  bootstrapper: ConfigurationBootstrapper = ConfigurationBootstrapper(),
  recorder: AppLifecycleRecording = AppLifecycleLogger.shared
) -> ConfigurationBootstrapResult? {
  bootstrap(load: { try bootstrapper.bootstrap() }, recorder: recorder)
}

@discardableResult
static func bootstrap(
  load: () throws -> ConfigurationBootstrapResult,
  recorder: AppLifecycleRecording
) -> ConfigurationBootstrapResult? {
  do {
    let result = try load()
    recorder.record(.configurationBootstrapLoaded(summaryDetail(result)))

    if !result.diagnostics.isEmpty {
      recorder.record(.configurationBootstrapWarning(diagnosticDetail(result.diagnostics)))
    }

    return result
  } catch {
    recorder.record(.configurationBootstrapWarning(failureDetail(error)))
    return nil
  }
}
```

- [ ] **Step 5: Implement command routing bootstrap**

Create `Ibudo/CommandRoutingLaunchBootstrap.swift`:

```swift
import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage

struct CommandRoutingRuntime {
  let router: ShortcutRouter
  let dispatcher: ActionDispatcher
  let diagnostics: [ShortcutResolutionDiagnostic]
  let conflictDiagnostics: [ShortcutConflictDiagnostic]
}

enum CommandRoutingLaunchBootstrap {
  static func runtime(configuration: ConfigurationBootstrapResult?) throws -> CommandRoutingRuntime {
    let registry = try ActionRegistry.builtIns()
    let keymap = configuration?.keymap ?? .defaults
    let build = EffectiveShortcutMap.build(keymap: keymap, registry: registry)
    return CommandRoutingRuntime(
      router: ShortcutRouter(map: build.map),
      dispatcher: ActionDispatcher(registry: registry),
      diagnostics: build.diagnostics,
      conflictDiagnostics: build.conflictDiagnostics
    )
  }

  @MainActor
  static func install(runtime: CommandRoutingRuntime?, monitorStore: CommandRoutingMonitorStore = .shared) {
    guard let runtime else { return }
    let monitor = AppShortcutMonitor { event, keyEvent in
      let context = ShortcutRouteContext(
        activeContexts: [.workspace],
        nativeTextInputFocused: event.window?.firstResponder is NSTextInputClient,
        firstResponderHasMarkedText: ShortcutEventAdapter.responderHasMarkedText(event.window?.firstResponder),
        actionContext: ActionContextSnapshot(focusedWindowID: event.window.map { String($0.windowNumber) })
      )
      let decision = runtime.router.route(keyEvent, context: context)
      if case .dispatch(let request, let actionContext) = decision {
        _ = runtime.dispatcher.dispatch(request, context: actionContext)
      }
      return decision
    }
    monitor.install()
    monitorStore.monitor = monitor
  }
}

@MainActor
final class CommandRoutingMonitorStore {
  static let shared = CommandRoutingMonitorStore()
  var monitor: AppShortcutMonitor?
}
```

- [ ] **Step 6: Wire app launch**

Modify `Ibudo/IbudoApp.swift`:

```swift
import IbudoAppShell
import SwiftUI

@main
struct IbudoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  private let windowAppearanceController = WindowAppearanceController()
  private let commandRoutingRuntime: CommandRoutingRuntime?

  init() {
    let configuration = ConfigurationLaunchBootstrap.bootstrap()
    StorageLaunchBootstrap.bootstrap()
    commandRoutingRuntime = try? CommandRoutingLaunchBootstrap.runtime(configuration: configuration)
  }

  var body: some Scene {
    WindowGroup {
      MainWindowView { window in
        windowAppearanceController.apply(to: window)
        appDelegate.observeMainWindow(window)
        CommandRoutingLaunchBootstrap.install(runtime: commandRoutingRuntime)
      }
    }
    .windowStyle(HiddenTitleBarWindowStyle())
    .defaultSize(width: 1200, height: 800)
    .commands {
      CommandGroup(replacing: .newItem) {}
      InspectorCommands()
    }
  }
}
```

- [ ] **Step 7: Run launch routing tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests
```

Expected: pass.

---

### Task 8: Tighten Boundary Tests And Project Membership

**Files:**

- Modify: `IbudoTests/Commands/CommandBoundaryTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add explicit storage-import boundary test**

Append to `CommandBoundaryTests`:

```swift
func testIbudoCommandsDoesNotImportIbudoStorage() throws {
  let root = repositoryRoot().appendingPathComponent("IbudoCommands")
  let files = try swiftFiles(in: root)

  XCTAssertFalse(files.isEmpty)
  for file in files {
    let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    XCTAssertFalse(
      forbiddenImport(in: source, modules: ["IbudoStorage"]),
      "\(file) must not import IbudoStorage")
  }
}
```

- [ ] **Step 2: Verify project file includes all new files**

Check `Ibudo.xcodeproj/project.pbxproj` for these source files in the correct groups and source phases:

```text
IbudoCore/Keymaps/KeymapContracts.swift -> IbudoCore sources
IbudoCommands/ShortcutResolution.swift -> IbudoCommands sources
IbudoCommands/ShortcutContextGraph.swift -> IbudoCommands sources
IbudoCommands/ShortcutRouter.swift -> IbudoCommands sources
IbudoCommands/ModifierHintState.swift -> IbudoCommands sources
IbudoAppShell/Commands/ShortcutEventAdapter.swift -> IbudoAppShell sources
IbudoAppShell/Commands/AppShortcutMonitor.swift -> IbudoAppShell sources
Ibudo/CommandRoutingLaunchBootstrap.swift -> Ibudo app sources
all new test files -> IbudoTests sources
```

- [ ] **Step 3: Run boundary tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/CommandBoundaryTests -only-testing:IbudoTests/ConfigurationBoundaryTests
```

Expected: pass.

---

### Task 9: Verification And Completion Evidence

**Files:**

- Create: `docs/specs/2026-06-03-ibudo-command-system-02-completion.md`

- [ ] **Step 1: Run focused command-system tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/ShortcutContextGraphTests -only-testing:IbudoTests/ShortcutRouterTests -only-testing:IbudoTests/ModifierHintStateTests -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: pass.

- [ ] **Step 2: Run storage/core/app-shell focused tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/KeymapContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: pass.

- [ ] **Step 3: Run full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

Expected: pass.

- [ ] **Step 4: Run format, lint, and whitespace checks**

Run:

```bash
just format
just lint
git diff --check
```

Expected: format completes, lint exits 0, and `git diff --check` reports no whitespace errors. Existing lint warnings are acceptable only if `just lint` exits 0.

- [ ] **Step 5: Write completion evidence**

Create `docs/specs/2026-06-03-ibudo-command-system-02-completion.md`:

```markdown
# command-system.02 Completion Evidence

Date: 2026-06-03

Implemented `command-system.02: Key Routing And Shortcut Resolution`.

## Scope Completed

- Moved shared keymap contracts into `IbudoCore`.
- Added registry-backed effective shortcut map validation.
- Added context-aware conflict detection.
- Added pure shortcut routing for recorder, modal, palette, composer, native input, app actions, terminal passthrough, and AppKit passthrough.
- Added text input and marked-text safety checks.
- Added AppKit event normalization and idempotent shortcut monitor installation.
- Added app launch assembly for registry, dispatcher, active keymap, and routing bridge.
- Added pure modifier hint state for future visible shortcut hints.
- Preserved boundaries: storage parses JSONC, commands does not import storage, and views do not define action metadata.

## Verification

Focused command-system tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/ShortcutContextGraphTests -only-testing:IbudoTests/ShortcutRouterTests -only-testing:IbudoTests/ModifierHintStateTests -only-testing:IbudoTests/CommandBoundaryTests
```

Focused storage/core/app-shell tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/KeymapContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Full test suite passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

Format, lint, and whitespace checks passed:

```sh
just format
just lint
git diff --check
```

## Explicit Exclusions

The task intentionally does not implement command palette UI, settings UI, shortcut recorder UI, visible shortcut hints, pane runtime operations, terminal runtime operations, Git execution, Activity Log persistence, confirmation modal UI, global hotkeys, key sequences, browser pane routing, or CLI/control socket behavior.
```

- [ ] **Step 6: Final status check**

Run:

```bash
git status --short
```

Expected: shows only files related to `command-system.02` plus the already-created design and plan docs. No commit unless explicitly requested.
