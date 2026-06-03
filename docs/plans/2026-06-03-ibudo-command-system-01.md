# Ibudo Command System 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Ibudo's stable native action registry, availability model, context snapshots, payload validation, confirmation gating, dispatch results, and built-in action catalog.

**Architecture:** Create `IbudoCommands` as a Foundation-only static library that imports `IbudoCore` and owns command-system behavior. Keep keymap parsing in `IbudoStorage`; command-system code exposes validation hooks but does not wire live key routing, palette UI, menus, pane runtime, terminal runtime, Git execution, or Activity Log persistence.

**Tech Stack:** Swift 6, Foundation, XCTest, Xcode macOS project, existing `IbudoCore` identity/diagnostic/pane primitives.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for each behavior group: write failing tests, run them, implement, rerun.
- Keep `IbudoCommands` free of SwiftUI, AppKit, SQLite, WebKit, libghostty, GRDB, and external process APIs.
- Do not add shortcut bindings to `ActionDescriptor`.
- Do not modify `IbudoStorage` keymap loading in this task.
- Use `unavailable(reason:)` for actions whose runtime surface does not exist yet.
- Run `git diff --check` before reporting completion.

## Files

- Create: `IbudoCommands/ActionDescriptor.swift`
- Create: `IbudoCommands/ActionContextSnapshot.swift`
- Create: `IbudoCommands/ActionRegistry.swift`
- Create: `IbudoCommands/ActionDispatcher.swift`
- Create: `IbudoCommands/BuiltInActions.swift`
- Create: `IbudoTests/Commands/ActionRegistryTests.swift`
- Create: `IbudoTests/Commands/ActionDispatcherTests.swift`
- Create: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Create: `IbudoTests/Commands/CommandBoundaryTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

## File Responsibilities

| File | Responsibility |
| --- | --- |
| `IbudoCommands/ActionDescriptor.swift` | Descriptor metadata, categories, contexts, side-effect flags, payload schema, availability, diagnostics, receipts, and handler result contracts. |
| `IbudoCommands/ActionContextSnapshot.swift` | Synthetic-test-friendly context snapshot values used by availability and dispatch. |
| `IbudoCommands/ActionRegistry.swift` | Registration, duplicate rejection, lookup, canonical ID resolution, alias support, and request validation. |
| `IbudoCommands/ActionDispatcher.swift` | Lookup, payload validation, availability revalidation, confirmation gating, handler execution, and dispatch result shaping. |
| `IbudoCommands/BuiltInActions.swift` | Built-in descriptors for the current default keymap action IDs. |
| `IbudoTests/Commands/*` | Focused XCTest coverage for registry, dispatch, built-ins, and module boundary rules. |

## Task 1: Add `IbudoCommands` Target Skeleton

**Files:**

- Create: `IbudoCommands/ActionDescriptor.swift`
- Create: `IbudoTests/Commands/ActionRegistryTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing target smoke test**

Create `IbudoTests/Commands/ActionRegistryTests.swift`:

```swift
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoCommands

final class ActionRegistryTests: XCTestCase {
  func testActionDescriptorCarriesStableIdentity() {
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
      handler: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) }
    )

    XCTAssertEqual(descriptor.id, ActionID("test.run"))
    XCTAssertEqual(descriptor.title, "Run Test")
    XCTAssertEqual(descriptor.category, .system)
    XCTAssertEqual(descriptor.context, .workspace)
  }
}
```

- [ ] **Step 2: Run the red target smoke test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-target-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests
```

Expected: FAIL because `IbudoCommands` and `ActionDescriptor` do not exist.

- [ ] **Step 3: Create the minimal descriptor file**

Create `IbudoCommands/ActionDescriptor.swift`:

```swift
import Foundation
import IbudoCore

public enum ActionCategory: String, CaseIterable, Sendable {
  case commandPalette = "Command Palette"
  case settings = "Settings"
  case pane = "Pane"
  case terminal = "Terminal"
  case git = "Git"
  case diagnostics = "Diagnostics"
  case system = "System"
}

public enum ActionContext: String, CaseIterable, Sendable {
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

public struct ActionPayloadSchema: Equatable, Sendable {
  public let fields: [String: ActionPayloadField]
  public let allowsUnknownFields: Bool

  public init(fields: [String: ActionPayloadField], allowsUnknownFields: Bool = false) {
    self.fields = fields
    self.allowsUnknownFields = allowsUnknownFields
  }

  public static let empty = ActionPayloadSchema(fields: [:])
}

public struct ActionPayloadField: Equatable, Sendable {
  public let valueType: ActionPayloadValueType
  public let isRequired: Bool

  public init(_ valueType: ActionPayloadValueType, required: Bool = true) {
    self.valueType = valueType
    self.isRequired = required
  }
}

public enum ActionPayloadValueType: Equatable, Sendable {
  case string
  case number
  case bool
  case null
}

public struct ActionSideEffects: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let mutatesSession = ActionSideEffects(rawValue: 1 << 0)
  public static let mutatesConfig = ActionSideEffects(rawValue: 1 << 1)
  public static let mutatesExternalState = ActionSideEffects(rawValue: 1 << 2)
}

public enum ActionAvailability: Equatable, Sendable {
  case available
  case unavailable(ActionUnavailable)
  case hidden(ActionUnavailable)
}

public struct ActionUnavailable: Equatable, Sendable {
  public let reason: String
  public let diagnosticCode: String

  public init(reason: String, diagnosticCode: String) {
    self.reason = reason
    self.diagnosticCode = diagnosticCode
  }
}

public struct ActionDispatchReceipt: Equatable, Sendable {
  public let actionID: ActionID

  public init(actionID: ActionID) {
    self.actionID = actionID
  }
}

public struct ActionDispatchDiagnostic: Equatable, Sendable {
  public let actionID: ActionID
  public let domain: DiagnosticDomain
  public let severity: DiagnosticSeverity
  public let recovery: RecoveryKind
  public let message: String
  public let diagnosticCode: String

  public init(
    actionID: ActionID,
    domain: DiagnosticDomain,
    severity: DiagnosticSeverity,
    recovery: RecoveryKind,
    message: String,
    diagnosticCode: String
  ) {
    self.actionID = actionID
    self.domain = domain
    self.severity = severity
    self.recovery = recovery
    self.message = message
    self.diagnosticCode = diagnosticCode
  }
}

public struct ActionDispatchFailure: Equatable, Sendable {
  public let message: String
  public let diagnostic: ActionDispatchDiagnostic

  public init(message: String, diagnostic: ActionDispatchDiagnostic) {
    self.message = message
    self.diagnostic = diagnostic
  }
}

public struct ActionConfirmationPrompt: Equatable, Sendable {
  public let title: String
  public let message: String
  public let destructive: Bool

  public init(title: String, message: String, destructive: Bool) {
    self.title = title
    self.message = message
    self.destructive = destructive
  }
}

public enum ActionDispatchResult: Equatable, Sendable {
  case succeeded(ActionDispatchReceipt)
  case unavailable(ActionUnavailable)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(ActionDispatchFailure)
}

public typealias ActionAvailabilityEvaluator = @Sendable (ActionContextSnapshot) -> ActionAvailability
public typealias ActionHandler = @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

public struct ActionDescriptor: Sendable {
  public let id: ActionID
  public let title: String
  public let category: ActionCategory
  public let context: ActionContext
  public let payloadSchema: ActionPayloadSchema
  public let sideEffects: ActionSideEffects
  public let requiresConfirmation: Bool
  public let recordsActivity: Bool
  public let availability: ActionAvailabilityEvaluator
  public let handler: ActionHandler

  public init(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema,
    sideEffects: ActionSideEffects,
    requiresConfirmation: Bool,
    recordsActivity: Bool,
    availability: @escaping ActionAvailabilityEvaluator,
    handler: @escaping ActionHandler
  ) {
    self.id = id
    self.title = title
    self.category = category
    self.context = context
    self.payloadSchema = payloadSchema
    self.sideEffects = sideEffects
    self.requiresConfirmation = requiresConfirmation
    self.recordsActivity = recordsActivity
    self.availability = availability
    self.handler = handler
  }
}
```

- [ ] **Step 4: Create the minimal context snapshot file**

Create `IbudoCommands/ActionContextSnapshot.swift`:

```swift
import Foundation
import IbudoCore

public struct ActionContextSnapshot: Equatable, Sendable {
  public var focusedWindowID: String?
  public var modalState: String?
  public var configState: String?
  public var keymapState: String?
  public var workspaceTab: WorkspaceTabContext?
  public var focusedPane: PaneActionContext?
  public var lastTerminalLikePane: TerminalLikeActionContext?
  public var activePanelMode: PanelModeID?
  public var selectedPanelItemID: String?
  public var repo: RepoActionContext?

  public init(
    focusedWindowID: String? = nil,
    modalState: String? = nil,
    configState: String? = nil,
    keymapState: String? = nil,
    workspaceTab: WorkspaceTabContext? = nil,
    focusedPane: PaneActionContext? = nil,
    lastTerminalLikePane: TerminalLikeActionContext? = nil,
    activePanelMode: PanelModeID? = nil,
    selectedPanelItemID: String? = nil,
    repo: RepoActionContext? = nil
  ) {
    self.focusedWindowID = focusedWindowID
    self.modalState = modalState
    self.configState = configState
    self.keymapState = keymapState
    self.workspaceTab = workspaceTab
    self.focusedPane = focusedPane
    self.lastTerminalLikePane = lastTerminalLikePane
    self.activePanelMode = activePanelMode
    self.selectedPanelItemID = selectedPanelItemID
    self.repo = repo
  }
}

public struct WorkspaceTabContext: Equatable, Sendable {
  public let id: WorkspaceTabID
  public let index: Int
  public let title: String

  public init(id: WorkspaceTabID, index: Int, title: String) {
    self.id = id
    self.index = index
    self.title = title
  }
}

public struct PaneActionContext: Equatable, Sendable {
  public let id: PaneContentID
  public let index: Int
  public let kind: PaneKind
  public let title: String
  public let localCWD: String?
  public let remoteCWD: String?

  public init(
    id: PaneContentID,
    index: Int,
    kind: PaneKind,
    title: String,
    localCWD: String? = nil,
    remoteCWD: String? = nil
  ) {
    self.id = id
    self.index = index
    self.kind = kind
    self.title = title
    self.localCWD = localCWD
    self.remoteCWD = remoteCWD
  }
}

public struct TerminalLikeActionContext: Equatable, Sendable {
  public let id: PaneContentID
  public let localCWD: String?
  public let remoteCWD: String?

  public init(id: PaneContentID, localCWD: String? = nil, remoteCWD: String? = nil) {
    self.id = id
    self.localCWD = localCWD
    self.remoteCWD = remoteCWD
  }
}

public struct RepoActionContext: Equatable, Sendable {
  public let root: String
  public let branch: String?
  public let hasStagedChanges: Bool
  public let hasUnstagedChanges: Bool
  public let selectedTarget: String?

  public init(
    root: String,
    branch: String? = nil,
    hasStagedChanges: Bool = false,
    hasUnstagedChanges: Bool = false,
    selectedTarget: String? = nil
  ) {
    self.root = root
    self.branch = branch
    self.hasStagedChanges = hasStagedChanges
    self.hasUnstagedChanges = hasUnstagedChanges
    self.selectedTarget = selectedTarget
  }
}
```

- [ ] **Step 5: Add the `IbudoCommands` target to the project**

Modify `Ibudo.xcodeproj/project.pbxproj` using the existing static library target pattern:

- Add `PBXFileReference` entries for `ActionDescriptor.swift` and `ActionContextSnapshot.swift`.
- Add `PBXBuildFile` entries for both source files.
- Add a `PBXGroup` named `IbudoCommands` under the main group, with `path = IbudoCommands`.
- Add `libIbudoCommands.a` to Products.
- Add a static library `PBXNativeTarget` named `IbudoCommands`.
- Add sources and frameworks build phases for `IbudoCommands`.
- Add a target dependency from `IbudoCommands` to `IbudoCore`.
- Add `IbudoCommands` as a target dependency and linked framework for `IbudoTests`.
- Add Debug/Release build configurations matching `IbudoCore`, with `PRODUCT_NAME = IbudoCommands`.
- Add the new target to the project `targets` list after `IbudoStorage` and before `IbudoTests`.

Use ID values after the existing `00000000000000000000013B` range, for example `000000000000000000000140` through `00000000000000000000015F`, and keep comments consistent with the existing file.

- [ ] **Step 6: Run the target smoke test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-target-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests/testActionDescriptorCarriesStableIdentity
```

Expected: PASS.

## Task 2: Registry Lookup, Duplicate Rejection, And Aliases

**Files:**

- Modify: `IbudoTests/Commands/ActionRegistryTests.swift`
- Create: `IbudoCommands/ActionRegistry.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Add failing registry tests**

Replace `IbudoTests/Commands/ActionRegistryTests.swift` with:

```swift
import IbudoCore
import XCTest

@testable import IbudoCommands

final class ActionRegistryTests: XCTestCase {
  func testRegistersAndLooksUpDescriptorByStableID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    XCTAssertTrue(registry.contains(id: "test.run"))
    XCTAssertEqual(registry.descriptor(for: "test.run")?.title, "Test Run")
    XCTAssertEqual(registry.allDescriptors().map(\.id), [ActionID("test.run")])
  }

  func testRejectsDuplicateActionIDs() {
    XCTAssertThrowsError(
      try ActionRegistry(descriptors: [
        Self.descriptor(id: "test.run"),
        Self.descriptor(id: "test.run"),
      ])
    ) { error in
      XCTAssertEqual(error as? ActionRegistryError, .duplicateActionID("test.run"))
    }
  }

  func testResolvesDeprecatedAliasToCanonicalID() throws {
    let registry = try ActionRegistry(
      descriptors: [Self.descriptor(id: "pane.split_right")],
      deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
    )

    XCTAssertEqual(registry.canonicalID(for: "pane.split_vertical"), "pane.split_right")
    XCTAssertEqual(registry.descriptor(for: "pane.split_vertical")?.id, "pane.split_right")
  }

  func testRejectsAliasThatCollidesWithRegisteredAction() {
    XCTAssertThrowsError(
      try ActionRegistry(
        descriptors: [
          Self.descriptor(id: "pane.split_right"),
          Self.descriptor(id: "pane.split_vertical"),
        ],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      )
    ) { error in
      XCTAssertEqual(error as? ActionRegistryError, .aliasCollidesWithActionID("pane.split_vertical"))
    }
  }

  private static func descriptor(id: ActionID) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Run",
      category: .system,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _ in .available },
      handler: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
```

- [ ] **Step 2: Run the red registry tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-registry-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests
```

Expected: FAIL because `ActionRegistry` does not exist.

- [ ] **Step 3: Implement registry lookup and alias support**

Create `IbudoCommands/ActionRegistry.swift`:

```swift
import Foundation
import IbudoCore

public enum ActionRegistryError: Error, Equatable, Sendable {
  case duplicateActionID(ActionID)
  case aliasCollidesWithActionID(ActionID)
  case aliasTargetsMissingAction(ActionID)
}

public struct ActionRegistry: Sendable {
  private let descriptorsByID: [ActionID: ActionDescriptor]
  private let orderedIDs: [ActionID]
  private let deprecatedAliases: [ActionID: ActionID]

  public init(
    descriptors: [ActionDescriptor],
    deprecatedAliases: [ActionID: ActionID] = [:]
  ) throws {
    var descriptorsByID: [ActionID: ActionDescriptor] = [:]
    var orderedIDs: [ActionID] = []

    for descriptor in descriptors {
      if descriptorsByID[descriptor.id] != nil {
        throw ActionRegistryError.duplicateActionID(descriptor.id)
      }
      descriptorsByID[descriptor.id] = descriptor
      orderedIDs.append(descriptor.id)
    }

    for alias in deprecatedAliases.keys {
      if descriptorsByID[alias] != nil {
        throw ActionRegistryError.aliasCollidesWithActionID(alias)
      }
    }

    for target in deprecatedAliases.values where descriptorsByID[target] == nil {
      throw ActionRegistryError.aliasTargetsMissingAction(target)
    }

    self.descriptorsByID = descriptorsByID
    self.orderedIDs = orderedIDs
    self.deprecatedAliases = deprecatedAliases
  }

  public func contains(id: ActionID) -> Bool {
    descriptor(for: id) != nil
  }

  public func descriptor(for id: ActionID) -> ActionDescriptor? {
    descriptorsByID[canonicalID(for: id)]
  }

  public func allDescriptors() -> [ActionDescriptor] {
    orderedIDs.compactMap { descriptorsByID[$0] }
  }

  public func canonicalID(for id: ActionID) -> ActionID {
    deprecatedAliases[id] ?? id
  }
}
```

- [ ] **Step 4: Add `ActionRegistry.swift` to the project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

- Add a `PBXFileReference` for `ActionRegistry.swift` under the `IbudoCommands` group.
- Add a `PBXBuildFile` for `ActionRegistry.swift in Sources`.
- Add the build file to the `IbudoCommands` sources phase.

- [ ] **Step 5: Run the registry tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-registry-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests
```

Expected: PASS.

## Task 3: Payload Validation

**Files:**

- Modify: `IbudoTests/Commands/ActionRegistryTests.swift`
- Modify: `IbudoCommands/ActionRegistry.swift`
- Modify: `IbudoCore/Actions/ActionContracts.swift`

- [ ] **Step 1: Add failing payload validation tests**

Append to `ActionRegistryTests`:

```swift
  func testValidateAcceptsMatchingPayload() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      ),
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")])
    )

    XCTAssertEqual(result, .valid(canonicalID: "git.discard_selected"))
  }

  func testValidateRejectsUnknownActionID() throws {
    let registry = try ActionRegistry(descriptors: [Self.descriptor(id: "test.run")])

    let result = registry.validate(ActionRequest(id: "missing.action"))

    XCTAssertEqual(result, .invalid(.unknownActionID("missing.action")))
  }

  func testValidateRejectsUnknownPayloadKey() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      ),
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["extra": .string("selection")])
    )

    XCTAssertEqual(result, .invalid(.unknownPayloadKey(actionID: "git.discard_selected", key: "extra")))
  }

  func testValidateRejectsWrongPayloadType() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      ),
    ])

    let result = registry.validate(
      ActionRequest(id: "git.discard_selected", payload: ["target": .bool(false)])
    )

    XCTAssertEqual(
      result,
      .invalid(.wrongPayloadType(actionID: "git.discard_selected", key: "target", expected: .string))
    )
  }

  func testValidateRejectsMissingRequiredPayload() throws {
    let registry = try ActionRegistry(descriptors: [
      Self.descriptor(
        id: "git.discard_selected",
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
      ),
    ])

    let result = registry.validate(ActionRequest(id: "git.discard_selected"))

    XCTAssertEqual(result, .invalid(.missingRequiredPayload(actionID: "git.discard_selected", key: "target")))
  }
```

Update the helper signature:

```swift
  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Run",
      category: .system,
      context: .workspace,
      payloadSchema: payloadSchema,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _ in .available },
      handler: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
```

- [ ] **Step 2: Run the red payload validation tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-payload-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests
```

Expected: FAIL because `ActionRequest.payload` is still `[String: String]` and validation types do not exist.

- [ ] **Step 3: Update `ActionRequest` to use typed payload values**

Modify `IbudoCore/Actions/ActionContracts.swift`:

```swift
public struct ActionID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    rawValue = value
  }
}

public enum ActionPayload: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct ActionRequest: Equatable, Sendable {
  public let id: ActionID
  public let payload: [String: ActionPayload]

  public init(id: ActionID, payload: [String: ActionPayload] = [:]) {
    self.id = id
    self.payload = payload
  }
}
```

Update existing tests or call sites using string payload values. The existing core test should become:

```swift
func testActionRequestsCarryStableActionIdentity() {
  let request = ActionRequest(id: "pane.split_right", payload: ["direction": .string("right")])

  XCTAssertEqual(request.id.rawValue, "pane.split_right")
  XCTAssertEqual(request.payload["direction"], .string("right"))
}
```

- [ ] **Step 4: Implement validation result types and validation**

Append to `IbudoCommands/ActionRegistry.swift`:

```swift
public enum ActionRequestValidationResult: Equatable, Sendable {
  case valid(canonicalID: ActionID)
  case invalid(ActionRequestValidationFailure)
}

public enum ActionRequestValidationFailure: Equatable, Sendable {
  case unknownActionID(ActionID)
  case unknownPayloadKey(actionID: ActionID, key: String)
  case wrongPayloadType(actionID: ActionID, key: String, expected: ActionPayloadValueType)
  case missingRequiredPayload(actionID: ActionID, key: String)
}

extension ActionRegistry {
  public func validate(_ request: ActionRequest) -> ActionRequestValidationResult {
    let canonicalID = canonicalID(for: request.id)
    guard let descriptor = descriptorsByID[canonicalID] else {
      return .invalid(.unknownActionID(request.id))
    }

    if !descriptor.payloadSchema.allowsUnknownFields {
      for key in request.payload.keys where descriptor.payloadSchema.fields[key] == nil {
        return .invalid(.unknownPayloadKey(actionID: canonicalID, key: key))
      }
    }

    for (key, field) in descriptor.payloadSchema.fields {
      guard let value = request.payload[key] else {
        if field.isRequired {
          return .invalid(.missingRequiredPayload(actionID: canonicalID, key: key))
        }
        continue
      }

      if !field.valueType.matches(value) {
        return .invalid(.wrongPayloadType(actionID: canonicalID, key: key, expected: field.valueType))
      }
    }

    return .valid(canonicalID: canonicalID)
  }
}

extension ActionPayloadValueType {
  func matches(_ value: ActionPayload) -> Bool {
    switch (self, value) {
    case (.string, .string), (.number, .number), (.bool, .bool), (.null, .null):
      true
    case (.string, _), (.number, _), (.bool, _), (.null, _):
      false
    }
  }
}
```

- [ ] **Step 5: Run payload and existing core tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-payload-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests -only-testing:IbudoTests/CoreContractTests
```

Expected: PASS.

## Task 4: Dispatcher Availability, Confirmation, And Failures

**Files:**

- Create: `IbudoTests/Commands/ActionDispatcherTests.swift`
- Create: `IbudoCommands/ActionDispatcher.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing dispatcher tests**

Create `IbudoTests/Commands/ActionDispatcherTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoCommands

final class ActionDispatcherTests: XCTestCase {
  func testUnknownActionReturnsFailure() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: []))

    let result = dispatcher.dispatch(ActionRequest(id: "missing.action"), context: ActionContextSnapshot())

    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.message, "Unknown action: missing.action")
    XCTAssertEqual(failure.diagnostic.domain, .system)
    XCTAssertEqual(failure.diagnostic.recovery, .needsUserAction)
  }

  func testInvalidPayloadDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .bool(false)]),
      context: ActionContextSnapshot()
    )

    XCTAssertFalse(executed.didExecute)
    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
  }

  func testUnavailableActionDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "pane.close",
      availability: { _ in .unavailable(ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")) },
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(ActionRequest(id: "pane.close"), context: ActionContextSnapshot())

    XCTAssertFalse(executed.didExecute)
    XCTAssertEqual(result, .unavailable(ActionUnavailable(reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")))
  }

  func testConfirmationRequiredActionDoesNotExecuteWithoutConfirmation() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      requiresConfirmation: true,
      confirmationPrompt: ActionConfirmationPrompt(
        title: "Discard Changes",
        message: "Discard selected changes?",
        destructive: true
      ),
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(ActionRequest(id: "git.discard_selected"), context: ActionContextSnapshot())

    XCTAssertFalse(executed.didExecute)
    XCTAssertEqual(
      result,
      .requiresConfirmation(ActionConfirmationPrompt(title: "Discard Changes", message: "Discard selected changes?", destructive: true))
    )
  }

  func testConfirmedActionExecutes() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      requiresConfirmation: true,
      confirmationPrompt: ActionConfirmationPrompt(
        title: "Discard Changes",
        message: "Discard selected changes?",
        destructive: true
      ),
      handler: { request, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed
    )

    XCTAssertTrue(executed.didExecute)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected")))
  }

  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty,
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    availability: @escaping ActionAvailabilityEvaluator = { _ in .available },
    handler: @escaping ActionHandler = { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Action",
      category: .system,
      context: .workspace,
      payloadSchema: payloadSchema,
      sideEffects: [],
      requiresConfirmation: requiresConfirmation,
      confirmationPrompt: confirmationPrompt,
      recordsActivity: false,
      availability: availability,
      handler: handler
    )
  }
}

final class ExecutionProbe: @unchecked Sendable {
  private(set) var didExecute = false

  func markExecuted() {
    didExecute = true
  }
}
```

- [ ] **Step 2: Run the red dispatcher tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-dispatch-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionDispatcherTests
```

Expected: FAIL because `ActionDispatcher`, `ActionDispatchConfirmation`, and `confirmationPrompt` do not exist.

- [ ] **Step 3: Add confirmation prompt to descriptors**

Modify the `ActionDescriptor` stored properties and initializer in `IbudoCommands/ActionDescriptor.swift`:

```swift
  public let requiresConfirmation: Bool
  public let confirmationPrompt: ActionConfirmationPrompt?
  public let recordsActivity: Bool
```

Update the initializer parameters:

```swift
    requiresConfirmation: Bool,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool,
```

Set:

```swift
    self.requiresConfirmation = requiresConfirmation
    self.confirmationPrompt = confirmationPrompt
    self.recordsActivity = recordsActivity
```

Existing call sites can omit `confirmationPrompt`.

- [ ] **Step 4: Implement the dispatcher**

Create `IbudoCommands/ActionDispatcher.swift`:

```swift
import Foundation
import IbudoCore

public enum ActionDispatchConfirmation: Equatable, Sendable {
  case notConfirmed
  case confirmed
}

public struct ActionDispatcher: Sendable {
  public let registry: ActionRegistry

  public init(registry: ActionRegistry) {
    self.registry = registry
  }

  public func dispatch(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation = .notConfirmed
  ) -> ActionDispatchResult {
    guard let descriptor = registry.descriptor(for: request.id) else {
      return .failed(Self.failure(
        actionID: request.id,
        message: "Unknown action: \(request.id.rawValue)",
        diagnosticCode: "unknown_action",
        recovery: .needsUserAction
      ))
    }

    switch registry.validate(request) {
    case .valid:
      break
    case .invalid:
      return .failed(Self.failure(
        actionID: descriptor.id,
        message: "Invalid payload for action: \(descriptor.id.rawValue)",
        diagnosticCode: "invalid_payload",
        recovery: .needsUserAction
      ))
    }

    switch descriptor.availability(context) {
    case .available:
      break
    case .unavailable(let unavailable), .hidden(let unavailable):
      return .unavailable(unavailable)
    }

    if descriptor.requiresConfirmation && confirmation != .confirmed {
      return .requiresConfirmation(
        descriptor.confirmationPrompt ?? ActionConfirmationPrompt(
          title: descriptor.title,
          message: "Confirm \(descriptor.title)?",
          destructive: descriptor.sideEffects.contains(.mutatesExternalState)
        )
      )
    }

    return descriptor.handler(request, context)
  }

  private static func failure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String,
    recovery: RecoveryKind
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .system,
        severity: .error,
        recovery: recovery,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
```

- [ ] **Step 5: Add `ActionDispatcher.swift` and tests to the project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

- Add `ActionDispatcher.swift` to the `IbudoCommands` group and sources phase.
- Add `Commands/ActionDispatcherTests.swift` to the `IbudoTests` group and sources phase.

- [ ] **Step 6: Run dispatcher tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-dispatch-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionDispatcherTests
```

Expected: PASS.

## Task 5: Built-In Action Catalog

**Files:**

- Create: `IbudoTests/Commands/BuiltInActionCatalogTests.swift`
- Create: `IbudoCommands/BuiltInActions.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing built-in catalog tests**

Create `IbudoTests/Commands/BuiltInActionCatalogTests.swift`:

```swift
import IbudoCore
import XCTest

@testable import IbudoCommands

final class BuiltInActionCatalogTests: XCTestCase {
  func testBuiltInRegistryContainsCurrentDefaultKeymapActionIDs() throws {
    let registry = try ActionRegistry.builtIns()

    XCTAssertEqual(
      Set(registry.allDescriptors().map(\.id)),
      Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))
    )
  }

  func testPaneActionsMutateSession() throws {
    let registry = try ActionRegistry.builtIns()

    XCTAssertTrue(try XCTUnwrap(registry.descriptor(for: "pane.split_right")).sideEffects.contains(.mutatesSession))
    XCTAssertTrue(try XCTUnwrap(registry.descriptor(for: "pane.split_down")).sideEffects.contains(.mutatesSession))
    XCTAssertTrue(try XCTUnwrap(registry.descriptor(for: "pane.close")).sideEffects.contains(.mutatesSession))
  }

  func testGitDiscardRequiresConfirmationAndMutatesExternalState() throws {
    let descriptor = try XCTUnwrap(try ActionRegistry.builtIns().descriptor(for: "git.discard_selected"))

    XCTAssertTrue(descriptor.requiresConfirmation)
    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    XCTAssertTrue(descriptor.recordsActivity)
  }

  func testGitCommitIsUnavailableWithoutRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(ActionRequest(id: "git.commit"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(ActionUnavailable(reason: "No Git repository is available for the focused context.", diagnosticCode: "missing_repo_context"))
    )
  }

  func testGitDiscardIsRuntimeUnavailableWhenRepoAndTargetExist() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      activePanelMode: .git,
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasUnstagedChanges: true, selectedTarget: "selection")
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: context
    )

    XCTAssertEqual(
      result,
      .unavailable(ActionUnavailable(reason: "Git runtime is not available yet.", diagnosticCode: "missing_git_runtime"))
    )
  }

  func testTerminalClearRequiresFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(ActionUnavailable(reason: "No focused terminal pane is available.", diagnosticCode: "missing_terminal_pane"))
    )
  }

  func testDescriptorsDoNotExposeShortcutBindings() throws {
    let descriptor = try XCTUnwrap(try ActionRegistry.builtIns().descriptor(for: "command_palette.open"))
    let mirrorLabels = Set(Mirror(reflecting: descriptor).children.compactMap(\.label))

    XCTAssertFalse(mirrorLabels.contains("defaultShortcut"))
    XCTAssertFalse(mirrorLabels.contains("shortcut"))
    XCTAssertFalse(mirrorLabels.contains("keyBinding"))
  }
}
```

- [ ] **Step 2: Run the red built-in tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-builtins-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/BuiltInActionCatalogTests
```

Expected: FAIL because `ActionRegistry.builtIns()` does not exist.

- [ ] **Step 3: Implement built-in descriptors**

Create `IbudoCommands/BuiltInActions.swift`:

```swift
import Foundation
import IbudoCore

extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try ActionRegistry(descriptors: BuiltInActions.descriptors)
  }
}

public enum BuiltInActions {
  public static let descriptors: [ActionDescriptor] = [
    descriptor(
      id: "command_palette.open",
      title: "Open Command Palette",
      category: .commandPalette,
      context: .workspace,
      unavailableReason: "Command palette UI is not available yet.",
      diagnosticCode: "missing_command_palette_ui"
    ),
    descriptor(
      id: "settings.open",
      title: "Open Settings",
      category: .settings,
      context: .workspace,
      unavailableReason: "Settings UI is not available yet.",
      diagnosticCode: "missing_settings_ui"
    ),
    descriptor(
      id: "pane.split_right",
      title: "Split Right",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      unavailableReason: "Pane runtime is not available yet.",
      diagnosticCode: "missing_pane_runtime"
    ),
    descriptor(
      id: "pane.split_down",
      title: "Split Down",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      unavailableReason: "Pane runtime is not available yet.",
      diagnosticCode: "missing_pane_runtime"
    ),
    descriptor(
      id: "terminal.clear",
      title: "Clear Terminal",
      category: .terminal,
      context: .terminalPane,
      availability: { context in
        guard context.focusedPane?.kind == .terminal else {
          return .unavailable(ActionUnavailable(reason: "No focused terminal pane is available.", diagnosticCode: "missing_terminal_pane"))
        }
        return .unavailable(ActionUnavailable(reason: "Terminal runtime is not available yet.", diagnosticCode: "missing_terminal_runtime"))
      }
    ),
    descriptor(
      id: "pane.close",
      title: "Close Pane",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      unavailableReason: "Pane runtime is not available yet.",
      diagnosticCode: "missing_pane_runtime"
    ),
    descriptor(
      id: "git.commit",
      title: "Commit",
      category: .git,
      context: .gitPanel,
      sideEffects: [.mutatesExternalState],
      recordsActivity: true,
      availability: { context in
        guard context.repo != nil else {
          return .unavailable(ActionUnavailable(reason: "No Git repository is available for the focused context.", diagnosticCode: "missing_repo_context"))
        }
        guard context.repo?.hasStagedChanges == true else {
          return .unavailable(ActionUnavailable(reason: "No staged changes are available to commit.", diagnosticCode: "missing_staged_changes"))
        }
        return .unavailable(ActionUnavailable(reason: "Git runtime is not available yet.", diagnosticCode: "missing_git_runtime"))
      }
    ),
    descriptor(
      id: "git.discard_selected",
      title: "Discard Selected Changes",
      category: .git,
      context: .gitPanel,
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
      sideEffects: [.mutatesExternalState],
      requiresConfirmation: true,
      confirmationPrompt: ActionConfirmationPrompt(
        title: "Discard Changes",
        message: "Discard selected changes?",
        destructive: true
      ),
      recordsActivity: true,
      availability: { context in
        guard let repo = context.repo else {
          return .unavailable(ActionUnavailable(reason: "No Git repository is available for the focused context.", diagnosticCode: "missing_repo_context"))
        }
        guard repo.selectedTarget != nil else {
          return .unavailable(ActionUnavailable(reason: "No Git change is selected.", diagnosticCode: "missing_git_selection"))
        }
        return .unavailable(ActionUnavailable(reason: "Git runtime is not available yet.", diagnosticCode: "missing_git_runtime"))
      }
    ),
  ]

  private static func descriptor(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool = false,
    unavailableReason: String,
    diagnosticCode: String
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: category,
      context: context,
      payloadSchema: payloadSchema,
      sideEffects: sideEffects,
      requiresConfirmation: requiresConfirmation,
      confirmationPrompt: confirmationPrompt,
      recordsActivity: recordsActivity,
      availability: { _ in .unavailable(ActionUnavailable(reason: unavailableReason, diagnosticCode: diagnosticCode)) }
    )
  }

  private static func descriptor(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool = false,
    availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: category,
      context: context,
      payloadSchema: payloadSchema,
      sideEffects: sideEffects,
      requiresConfirmation: requiresConfirmation,
      confirmationPrompt: confirmationPrompt,
      recordsActivity: recordsActivity,
      availability: availability,
      handler: { request, _ in
        .unavailable(ActionUnavailable(reason: "No handler is available for \(request.id.rawValue).", diagnosticCode: "missing_handler"))
      }
    )
  }
}
```

- [ ] **Step 4: Add built-in files to the project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

- Add `BuiltInActions.swift` to the `IbudoCommands` group and sources phase.
- Add `Commands/BuiltInActionCatalogTests.swift` to the `IbudoTests` group and sources phase.

- [ ] **Step 5: Run built-in catalog tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-builtins-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/BuiltInActionCatalogTests
```

Expected: PASS.

## Task 6: Boundary Tests

**Files:**

- Create: `IbudoTests/Commands/CommandBoundaryTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write boundary tests**

Create `IbudoTests/Commands/CommandBoundaryTests.swift`:

The final test should extract Swift import declarations instead of scanning raw source text. It must catch ordinary imports, typed imports, attributed imports, access-level imports, semicolon-separated imports, multi-line imports, and imported declarations such as `import let`, while ignoring comments and string literals. `IbudoCommands` should be guarded with an import allowlist of `Foundation` and `IbudoCore`, not a narrow forbidden-module list.

```swift
import XCTest

final class CommandBoundaryTests: XCTestCase {
  func testIbudoCommandsOnlyImportsFoundationAndCore() throws {
    let allowedModules = Set(["Foundation", "IbudoCore"])
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("IbudoCommands")

    let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
      .filter { $0.hasSuffix(".swift") }

    for file in files {
      let url = root.appendingPathComponent(file)
      let source = try String(contentsOf: url, encoding: .utf8)
      XCTAssertTrue(Set(importedModules(in: source)).isSubset(of: allowedModules))
    }
  }

  func testIbudoStorageDoesNotImportIbudoCommands() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("IbudoStorage")

    let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
      .filter { $0.hasSuffix(".swift") }

    for file in files {
      let source = try String(
        contentsOf: root.appendingPathComponent(file),
        encoding: .utf8
      )
      XCTAssertFalse(source.contains("import IbudoCommands"), "\(file) must not import IbudoCommands")
    }
  }
}
```

- [ ] **Step 2: Add boundary tests to the project**

Modify `Ibudo.xcodeproj/project.pbxproj`:

- Add `Commands/CommandBoundaryTests.swift` to the `IbudoTests` group and sources phase.

- [ ] **Step 3: Run boundary tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-boundary CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: PASS.

## Task 7: Focused And Full Verification

**Files:**

- No planned file changes.

- [ ] **Step 1: Run focused command-system tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActionRegistryTests -only-testing:IbudoTests/ActionDispatcherTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/CommandBoundaryTests
```

Expected: PASS.

- [ ] **Step 2: Run keymap/core regression tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-regression CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CoreContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests
```

Expected: PASS.

- [ ] **Step 3: Run the full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 4: Run build verification**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command-system-01-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 5: Run format and lint**

Run:

```bash
just format
just lint
```

Expected: both commands exit 0. SwiftLint warnings are acceptable only if they are existing warnings and the command exits 0.

- [ ] **Step 6: Run whitespace check**

Run:

```bash
git diff --check
```

Expected: no output and exit 0.

## Self-Review Checklist

- Spec coverage: tasks cover `IbudoCommands` target creation, descriptor metadata, absence of shortcut fields, context snapshots, registry lookup, alias support, validation helpers, dispatch revalidation, confirmation gating, built-in actions, diagnostics, module boundaries, and verification.
- Scope: no key routing, palette UI, menu wiring, settings UI, pane runtime, terminal runtime, Git execution, Activity Log persistence, or CLI behavior is included.
- Type consistency: `ActionID`, `ActionRequest`, `ActionPayload`, `ActionDescriptor`, `ActionRegistry`, `ActionDispatcher`, and result types are introduced before use in later tasks.
- Project consistency: target wiring follows the existing `IbudoCore`, `IbudoAppShell`, and `IbudoStorage` static library pattern.
- Shortcut ownership: descriptors do not include `defaultShortcut`, `shortcut`, or key binding fields.
