# Ibudo Activity Diagnostics 02 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Ibudo's local runtime trace/log policy with bounded NDJSON spans, OSLog fallback, startup/action instrumentation, and Activity Event correlation through trace and span IDs.

**Architecture:** Add a focused `IbudoDiagnostics` target for trace contracts, redaction, file writing, and recorder APIs. Keep Activity Events in `IbudoStorage`; app launch code wires traces and copies trace/span IDs into activity drafts. Do not add diagnostics UI, export archives, CLI diagnostics, terminal runtime, Git runtime, SSH runtime, or browser runtime behavior in this task.

**Tech Stack:** Swift 6, XCTest, Foundation, OSLog, Xcode macOS project, existing `IbudoCore`, `IbudoStorage`, `IbudoCommands`, `IbudoAppShell`, and `Ibudo` targets.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD: write the focused failing test, run it, implement the smallest passing code, rerun.
- Keep `IbudoDiagnostics` free of SwiftUI, AppKit, GRDB, SQLite, WebKit, libghostty, `IbudoStorage`, `IbudoCommands`, `IbudoAppShell`, and external process APIs.
- Runtime traces must be written outside SQLite.
- Activity Events remain the only SQLite-backed activity history.
- Terminal byte streams, full terminal output, full command output, cookies, auth headers, private keys, and environment dumps must not be persisted.
- Run `git diff --check` before reporting completion.

## Files

Create:

- `IbudoCore/Diagnostics/SensitiveDataRedaction.swift`
- `IbudoDiagnostics/RuntimeTraceContracts.swift`
- `IbudoDiagnostics/RuntimeTraceIDGenerator.swift`
- `IbudoDiagnostics/RuntimeTraceRedactor.swift`
- `IbudoDiagnostics/RuntimeTraceNDJSONEncoder.swift`
- `IbudoDiagnostics/RuntimeTraceFileWriter.swift`
- `IbudoDiagnostics/RuntimeTraceRecorder.swift`
- `IbudoDiagnostics/DiagnosticsPathResolver.swift`
- `IbudoDiagnostics/PaneLifecycleTraceRecorder.swift`
- `IbudoDiagnostics/AsyncServiceTraceRecorder.swift`
- `IbudoDiagnostics/ExternalOperationTraceRecorder.swift`
- `Ibudo/DiagnosticLifecycleRecorder.swift`
- `IbudoTests/Diagnostics/RuntimeTraceContractTests.swift`
- `IbudoTests/Core/SensitiveDataRedactionTests.swift`
- `IbudoTests/Diagnostics/RuntimeTraceRedactorTests.swift`
- `IbudoTests/Diagnostics/RuntimeTraceNDJSONEncoderTests.swift`
- `IbudoTests/Diagnostics/RuntimeTraceFileWriterTests.swift`
- `IbudoTests/Diagnostics/RuntimeTraceRecorderTests.swift`
- `IbudoTests/Diagnostics/DiagnosticsPathResolverTests.swift`
- `IbudoTests/Diagnostics/DiagnosticLifecycleRecorderTests.swift`
- `IbudoTests/Diagnostics/PaneLifecycleTraceRecorderTests.swift`
- `IbudoTests/Diagnostics/AsyncServiceTraceRecorderTests.swift`
- `IbudoTests/Diagnostics/ExternalOperationTraceRecorderTests.swift`
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-completion.md` after verification

Modify:

- `Ibudo.xcodeproj/project.pbxproj`
- `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- `IbudoStorage/Activity/ActivityEventRedactor.swift`
- `Ibudo/DiagnosticLifecycleRecorder.swift`
- `Ibudo/ActivityLaunchRecorder.swift`
- `Ibudo/ConfigurationLaunchBootstrap.swift`
- `Ibudo/StorageLaunchBootstrap.swift`
- `Ibudo/CommandRoutingLaunchBootstrap.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/IbudoApp.swift`
- `IbudoTests/ActivityLaunchRecorderTests.swift`
- `IbudoTests/ConfigurationLaunchBootstrapTests.swift`
- `IbudoTests/StorageLaunchBootstrapTests.swift`
- `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- `docs/specs/2026-06-02-ibudo-task-completion.md` after verification

## File Responsibilities

| File | Responsibility |
| --- | --- |
| `SensitiveDataRedaction.swift` | Core-only sensitive key normalization, authorization-looking string redaction, and generic string truncation shared by activity and runtime redactors. |
| `RuntimeTraceContracts.swift` | Trace context, categories, status, attribute values, span events, completed span records, writer limits, and retention policy. |
| `RuntimeTraceIDGenerator.swift` | Local unique trace/span ID generation. |
| `RuntimeTraceRedactor.swift` | Runtime-trace-specific wrapper over shared sensitive-data policy, trace attribute/event limits, error text redaction, and event count bounds. |
| `RuntimeTraceNDJSONEncoder.swift` | Encode one sanitized completed span into one JSON object line. |
| `RuntimeTraceFileWriter.swift` | Create log directory, enqueue lines, flush on utility queue, rotate by size, prune by retention, and expose deterministic test hooks. |
| `RuntimeTraceRecorder.swift` | Start/finish/fail/cancel spans, scoped sync helper, parent context propagation, and writer handoff. |
| `DiagnosticsPathResolver.swift` | Resolve `~/Library/Logs/Ibudo/runtime.trace.ndjson` and allow test override roots. |
| `Ibudo/DiagnosticLifecycleRecorder.swift` | App-target bridge from existing lifecycle events to OSLog and optional runtime traces. |
| `PaneLifecycleTraceRecorder.swift` | Typed synthetic/future-ready pane lifecycle span helpers. |
| `AsyncServiceTraceRecorder.swift` | Typed synthetic/future-ready async service span helpers for task IDs, stale-result discard events, cancellation, and failures. |
| `ExternalOperationTraceRecorder.swift` | Typed synthetic/future-ready external operation span helpers for Git, GitHub, SSH, file tree, and browser services. |

---

### Task 1: Add Diagnostics Target And Trace Contracts

**Files:**

- Create: `IbudoDiagnostics/RuntimeTraceContracts.swift`
- Create: `IbudoDiagnostics/RuntimeTraceIDGenerator.swift`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/Diagnostics/RuntimeTraceContractTests.swift`
- Test: `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`

- [ ] **Step 1: Write failing contract tests**

Create `IbudoTests/Diagnostics/RuntimeTraceContractTests.swift`:

```swift
import IbudoCore
import IbudoDiagnostics
import XCTest

final class RuntimeTraceContractTests: XCTestCase {
  func testTraceContextStoresParentChildIdentity() {
    let context = RuntimeTraceContext(
      traceID: "trace-1",
      spanID: "span-2",
      parentSpanID: "span-1"
    )

    XCTAssertEqual(context.traceID, "trace-1")
    XCTAssertEqual(context.spanID, "span-2")
    XCTAssertEqual(context.parentSpanID, "span-1")
  }

  func testSpanRecordStoresTimingStatusAttributesAndEvents() {
    let started = Date(timeIntervalSince1970: 1_800_000_000)
    let ended = Date(timeIntervalSince1970: 1_800_000_001.25)
    let record = RuntimeTraceSpanRecord(
      name: "action.dispatch",
      category: .action,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1"),
      startedAt: started,
      endedAt: ended,
      status: .failed,
      attributes: [
        "action.id": .string("terminal.clear"),
        "duration.expected": .number(1),
        "has.context": .bool(true),
      ],
      events: [
        RuntimeTraceEvent(
          name: "activity_event.append.failed",
          occurredAt: ended,
          attributes: ["diagnostic_code": .string("activity_event_append_failed")]
        )
      ],
      error: RuntimeTraceError(summary: "Dispatch failed", detail: "No focused pane")
    )

    XCTAssertEqual(record.name, "action.dispatch")
    XCTAssertEqual(record.category, .action)
    XCTAssertEqual(record.durationMS, 1_250)
    XCTAssertEqual(record.status, .failed)
    XCTAssertEqual(record.events.first?.name, "activity_event.append.failed")
    XCTAssertEqual(record.error?.summary, "Dispatch failed")
  }

  func testDefaultLimitsMatchRuntimeTracePolicy() {
    XCTAssertEqual(RuntimeTraceWriterLimits.default.activeFileMaxBytes, 8 * 1_024 * 1_024)
    XCTAssertEqual(RuntimeTraceWriterLimits.default.pendingLineLimit, 1_024)
    XCTAssertEqual(RuntimeTraceWriterLimits.default.rotatedFileHardLimit, 16)
    XCTAssertEqual(RuntimeTraceRedactionLimits.default.attributeJSONMaxBytes, 16 * 1_024)
    XCTAssertEqual(RuntimeTraceRedactionLimits.default.eventCountLimit, 64)
  }

  func testIDGeneratorProducesDistinctCompactIdentifiers() {
    let generator = RuntimeTraceIDGenerator()

    let first = generator.makeTraceID()
    let second = generator.makeTraceID()
    let span = generator.makeSpanID()

    XCTAssertNotEqual(first, second)
    XCTAssertFalse(first.isEmpty)
    XCTAssertFalse(span.isEmpty)
    XCTAssertFalse(first.contains(" "))
    XCTAssertFalse(span.contains(" "))
  }
}
```

Add this assertion to `IbudoTests/Core/ModuleBoundaryDescriptorTests.swift`:

```swift
func testDiagnosticsBoundaryDoesNotImportRuntimeOrStorageLayers() {
  let diagnostics = ModuleBoundaryDescriptor.futureModules.first { $0.id == .diagnostics }

  XCTAssertEqual(diagnostics?.allowedDependencies, [.core])
  XCTAssertEqual(
    diagnostics?.forbiddenDependencies,
    [.appShell, .commands, .storage, .swiftUI, .appKit, .sqlite, .webKit, .libghostty, .externalProcess]
  )
}
```

- [ ] **Step 2: Run the red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-contract-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceContractTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests
```

Expected: FAIL because `IbudoDiagnostics` and trace types do not exist.

- [ ] **Step 3: Add the diagnostics target and contracts**

Create `IbudoDiagnostics/RuntimeTraceContracts.swift`:

```swift
import Foundation
import IbudoCore

public enum RuntimeTraceCategory: String, CaseIterable, Equatable, Sendable {
  case startup
  case action
  case palette
  case storage
  case configuration
  case paneLifecycle = "pane_lifecycle"
  case asyncService = "async_service"
  case externalOperation = "external_operation"
  case diagnostics
}

public enum RuntimeTraceStatus: String, CaseIterable, Equatable, Sendable {
  case succeeded
  case failed
  case cancelled
}

public enum RuntimeTraceAttributeValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct RuntimeTraceContext: Equatable, Sendable {
  public let traceID: String
  public let spanID: String
  public let parentSpanID: String?

  public init(traceID: String, spanID: String, parentSpanID: String? = nil) {
    self.traceID = traceID
    self.spanID = spanID
    self.parentSpanID = parentSpanID
  }

  public func child(spanID: String) -> RuntimeTraceContext {
    RuntimeTraceContext(traceID: traceID, spanID: spanID, parentSpanID: self.spanID)
  }
}

public struct RuntimeTraceEvent: Equatable, Sendable {
  public let name: String
  public let occurredAt: Date
  public let attributes: [String: RuntimeTraceAttributeValue]

  public init(
    name: String,
    occurredAt: Date = Date(),
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    self.name = name
    self.occurredAt = occurredAt
    self.attributes = attributes
  }
}

public struct RuntimeTraceError: Equatable, Sendable {
  public let summary: String
  public let detail: String?

  public init(summary: String, detail: String? = nil) {
    self.summary = summary
    self.detail = detail
  }
}

public struct RuntimeTraceSpanRecord: Equatable, Sendable {
  public let name: String
  public let category: RuntimeTraceCategory
  public let context: RuntimeTraceContext
  public let startedAt: Date
  public let endedAt: Date
  public let status: RuntimeTraceStatus
  public let attributes: [String: RuntimeTraceAttributeValue]
  public let events: [RuntimeTraceEvent]
  public let error: RuntimeTraceError?

  public var durationMS: Int {
    max(0, Int((endedAt.timeIntervalSince(startedAt) * 1_000).rounded()))
  }

  public init(
    name: String,
    category: RuntimeTraceCategory,
    context: RuntimeTraceContext,
    startedAt: Date,
    endedAt: Date,
    status: RuntimeTraceStatus,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    events: [RuntimeTraceEvent] = [],
    error: RuntimeTraceError? = nil
  ) {
    self.name = name
    self.category = category
    self.context = context
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.status = status
    self.attributes = attributes
    self.events = events
    self.error = error
  }
}

public struct RuntimeTraceWriterLimits: Equatable, Sendable {
  public let activeFileMaxBytes: Int
  public let pendingLineLimit: Int
  public let rotatedFileHardLimit: Int

  public static let `default` = RuntimeTraceWriterLimits(
    activeFileMaxBytes: 8 * 1_024 * 1_024,
    pendingLineLimit: 1_024,
    rotatedFileHardLimit: 16
  )

  public init(activeFileMaxBytes: Int, pendingLineLimit: Int, rotatedFileHardLimit: Int) {
    self.activeFileMaxBytes = max(1, activeFileMaxBytes)
    self.pendingLineLimit = max(1, pendingLineLimit)
    self.rotatedFileHardLimit = max(1, rotatedFileHardLimit)
  }
}

public struct RuntimeTraceRedactionLimits: Equatable, Sendable {
  public let stringValueMaxLength: Int
  public let attributeJSONMaxBytes: Int
  public let eventAttributeJSONMaxBytes: Int
  public let eventCountLimit: Int

  public static let `default` = RuntimeTraceRedactionLimits(
    stringValueMaxLength: 2_000,
    attributeJSONMaxBytes: 16 * 1_024,
    eventAttributeJSONMaxBytes: 8 * 1_024,
    eventCountLimit: 64
  )

  public init(
    stringValueMaxLength: Int,
    attributeJSONMaxBytes: Int,
    eventAttributeJSONMaxBytes: Int,
    eventCountLimit: Int
  ) {
    self.stringValueMaxLength = max(1, stringValueMaxLength)
    self.attributeJSONMaxBytes = max(2, attributeJSONMaxBytes)
    self.eventAttributeJSONMaxBytes = max(2, eventAttributeJSONMaxBytes)
    self.eventCountLimit = max(0, eventCountLimit)
  }
}

public struct RuntimeTraceRetentionPolicy: Equatable, Sendable {
  public let retentionDays: Int
  public let rotatedFileHardLimit: Int

  public static let `default` = RuntimeTraceRetentionPolicy(retentionDays: 7, rotatedFileHardLimit: 16)

  public init(retentionDays: Int, rotatedFileHardLimit: Int = 16) {
    self.retentionDays = max(0, retentionDays)
    self.rotatedFileHardLimit = max(1, rotatedFileHardLimit)
  }
}
```

Create `IbudoDiagnostics/RuntimeTraceIDGenerator.swift`:

```swift
import Foundation

public struct RuntimeTraceIDGenerator: Sendable {
  public init() {}

  public func makeTraceID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  }

  public func makeSpanID() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
  }
}
```

Modify the diagnostics boundary in `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift` so it forbids commands and storage:

```swift
ModuleBoundaryDescriptor(
  id: .diagnostics,
  allowedDependencies: [.core],
  forbiddenDependencies: [.appShell, .commands, .storage, .swiftUI, .appKit, .sqlite, .webKit, .libghostty, .externalProcess]
)
```

Add the `IbudoDiagnostics` target to `Ibudo.xcodeproj/project.pbxproj` and link it to the app and tests the same way `IbudoCommands` and `IbudoStorage` are linked.

- [ ] **Step 4: Run the contract tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-contract-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceContractTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests
```

Expected: PASS.

---

### Task 2: Add Redaction And NDJSON Encoding

**Files:**

- Create: `IbudoCore/Diagnostics/SensitiveDataRedaction.swift`
- Create: `IbudoDiagnostics/RuntimeTraceRedactor.swift`
- Create: `IbudoDiagnostics/RuntimeTraceNDJSONEncoder.swift`
- Test: `IbudoTests/Core/SensitiveDataRedactionTests.swift`
- Test: `IbudoTests/Diagnostics/RuntimeTraceRedactorTests.swift`
- Test: `IbudoTests/Diagnostics/RuntimeTraceNDJSONEncoderTests.swift`
- Test: `IbudoTests/Storage/ActivityEventRedactorTests.swift`
- Modify: `IbudoStorage/Activity/ActivityEventRedactor.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing shared redaction tests**

Create `IbudoTests/Core/SensitiveDataRedactionTests.swift`:

```swift
import IbudoCore
import XCTest

final class SensitiveDataRedactionTests: XCTestCase {
  func testSensitiveKeyDetectionNormalizesCommonKeyShapes() {
    XCTAssertTrue(SensitiveDataRedaction.isSensitiveKey("apiKey"))
    XCTAssertTrue(SensitiveDataRedaction.isSensitiveKey("api_key"))
    XCTAssertTrue(SensitiveDataRedaction.isSensitiveKey("api-key"))
    XCTAssertTrue(SensitiveDataRedaction.isSensitiveKey("private.key"))
    XCTAssertTrue(SensitiveDataRedaction.isSensitiveKey("authorization"))
    XCTAssertFalse(SensitiveDataRedaction.isSensitiveKey("repoPath"))
  }

  func testRedactsAuthorizationLookingStrings() {
    XCTAssertEqual(
      SensitiveDataRedaction.redactAuthorization(in: "Authorization: Bearer abc123", replacement: "[redacted]"),
      "Authorization: [redacted]"
    )
    XCTAssertEqual(
      SensitiveDataRedaction.redactAuthorization(in: "Bearer abc123", replacement: "[redacted]"),
      "[redacted]"
    )
    XCTAssertEqual(
      SensitiveDataRedaction.redactAuthorization(in: "Basic abc123", replacement: "[REDACTED]"),
      "[REDACTED]"
    )
  }

  func testTruncatesWithEllipsisWhenRequested() {
    XCTAssertEqual(SensitiveDataRedaction.truncate("abcdefghijklmnop", limit: 8, ellipsis: "..."), "abcdefgh...")
    XCTAssertEqual(SensitiveDataRedaction.truncate("abcdefghijklmnop", limit: 8, ellipsis: ""), "abcdefgh")
  }
}
```

- [ ] **Step 2: Write failing runtime redactor tests**

Create `IbudoTests/Diagnostics/RuntimeTraceRedactorTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class RuntimeTraceRedactorTests: XCTestCase {
  func testRedactsSecretLikeKeysAndAuthorizationValues() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "api_key": .string("abc123"),
        "authorization": .string("Bearer secret-token"),
        "safe": .string("visible"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["api_key"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["authorization"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["safe"], .string("visible"))
  }

  func testRedactsCamelCaseSecretKeys() throws {
    let redactor = RuntimeTraceRedactor()
    let record = span(
      attributes: [
        "apiKey": .string("abc123"),
        "privateKey": .string("private"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["apiKey"], .string("[REDACTED]"))
    XCTAssertEqual(sanitized.attributes["privateKey"], .string("[REDACTED]"))
  }

  func testTruncatesLongStringsAndEvents() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 8,
        attributeJSONMaxBytes: 128,
        eventAttributeJSONMaxBytes: 128,
        eventCountLimit: 1
      )
    )
    let record = span(
      attributes: ["message": .string("abcdefghijklmnop")],
      events: [
        RuntimeTraceEvent(name: "one"),
        RuntimeTraceEvent(name: "two"),
      ]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["message"], .string("abcdefgh..."))
    XCTAssertEqual(sanitized.events.map(\.name), ["one"])
    XCTAssertEqual(sanitized.attributes["trace.events_dropped"], .number(1))
  }

  func testRedactsAndTruncatesErrorText() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 8,
        attributeJSONMaxBytes: 128,
        eventAttributeJSONMaxBytes: 128,
        eventCountLimit: 64
      )
    )
    let record = RuntimeTraceSpanRecord(
      name: "action.dispatch",
      category: .action,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .failed,
      error: RuntimeTraceError(
        summary: "Bearer secret",
        detail: "abcdefghijklmnop"
      )
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.error?.summary, "[REDACTED]")
    XCTAssertEqual(sanitized.error?.detail, "abcdefgh...")
  }

  func testTruncatesLongEventNames() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 8,
        attributeJSONMaxBytes: 128,
        eventAttributeJSONMaxBytes: 128,
        eventCountLimit: 64
      )
    )
    let record = span(
      attributes: [:],
      events: [RuntimeTraceEvent(name: "abcdefghijklmnop")]
    )

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.events.first?.name, "abcdefgh...")
  }

  func testBoundsOversizedAttributeMaps() throws {
    let redactor = RuntimeTraceRedactor(
      limits: RuntimeTraceRedactionLimits(
        stringValueMaxLength: 2_000,
        attributeJSONMaxBytes: 48,
        eventAttributeJSONMaxBytes: 48,
        eventCountLimit: 64
      )
    )
    let record = span(attributes: ["large": .string(String(repeating: "x", count: 500))])

    let sanitized = try redactor.sanitize(record)

    XCTAssertEqual(sanitized.attributes["trace.attributes_truncated"], .bool(true))
  }

  private func span(
    attributes: [String: RuntimeTraceAttributeValue],
    events: [RuntimeTraceEvent] = []
  ) -> RuntimeTraceSpanRecord {
    RuntimeTraceSpanRecord(
      name: "action.dispatch",
      category: .action,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .succeeded,
      attributes: attributes,
      events: events
    )
  }
}
```

- [ ] **Step 3: Write failing activity redactor regression tests**

In `IbudoTests/Storage/ActivityEventRedactorTests.swift`, add:

```swift
func testRedactsCamelCaseSecretMetadataKeys() throws {
  let redactor = ActivityEventRedactor()
  let draft = ActivityEventDraft(
    category: .system,
    eventType: "system.test",
    severity: .warning,
    status: .failed,
    summary: "Failure",
    metadata: [
      "apiKey": .string("abc123"),
      "privateKey": .string("private"),
    ]
  )

  let sanitized = try redactor.sanitize(draft)

  XCTAssertEqual(sanitized.metadata["apiKey"], .string("[redacted]"))
  XCTAssertEqual(sanitized.metadata["privateKey"], .string("[redacted]"))
}

func testRedactsStandaloneAuthorizationStrings() throws {
  let redactor = ActivityEventRedactor()
  let draft = ActivityEventDraft(
    category: .system,
    eventType: "system.test",
    severity: .warning,
    status: .failed,
    summary: "Bearer secret-token",
    message: "Basic secret-token",
    metadata: ["detail": .string("Bearer secret-token")]
  )

  let sanitized = try redactor.sanitize(draft)

  XCTAssertEqual(sanitized.summary, "[redacted]")
  XCTAssertEqual(sanitized.message, "[redacted]")
  XCTAssertEqual(sanitized.metadata["detail"], .string("[redacted]"))
}
```

- [ ] **Step 4: Write failing encoder tests**

Create `IbudoTests/Diagnostics/RuntimeTraceNDJSONEncoderTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class RuntimeTraceNDJSONEncoderTests: XCTestCase {
  func testEncodesOneSpanAsOneJSONLine() throws {
    let encoder = RuntimeTraceNDJSONEncoder()
    let record = RuntimeTraceSpanRecord(
      name: "startup.storage",
      category: .startup,
      context: RuntimeTraceContext(traceID: "trace-1", spanID: "span-1", parentSpanID: "span-0"),
      startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      endedAt: Date(timeIntervalSince1970: 1_800_000_001),
      status: .failed,
      attributes: ["storage.path": .string("/tmp/ibudo.sqlite")],
      events: [RuntimeTraceEvent(name: "storage.recovered", occurredAt: Date(timeIntervalSince1970: 1_800_000_001))],
      error: RuntimeTraceError(summary: "Storage failed", detail: "migrated fresh database")
    )

    let line = try encoder.encodeLine(record)

    XCTAssertFalse(line.contains("\n"))
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    XCTAssertEqual(object["name"] as? String, "startup.storage")
    XCTAssertEqual(object["category"] as? String, "startup")
    XCTAssertEqual(object["traceId"] as? String, "trace-1")
    XCTAssertEqual(object["spanId"] as? String, "span-1")
    XCTAssertEqual(object["parentSpanId"] as? String, "span-0")
    XCTAssertEqual(object["durationMs"] as? Int, 1_000)
    XCTAssertEqual(object["status"] as? String, "failed")
    XCTAssertNotNil(object["attributes"] as? [String: Any])
    XCTAssertNotNil(object["events"] as? [[String: Any]])
    XCTAssertNotNil(object["error"] as? [String: Any])
  }
}
```

- [ ] **Step 5: Run the red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-redaction-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/SensitiveDataRedactionTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/RuntimeTraceRedactorTests -only-testing:IbudoTests/RuntimeTraceNDJSONEncoderTests
```

Expected: FAIL because the shared helper, runtime redactor, and encoder do not exist or do not yet satisfy the new regression tests.

- [ ] **Step 6: Implement shared helper, redactors, and encoder**

Create `IbudoCore/Diagnostics/SensitiveDataRedaction.swift`:

```swift
import Foundation

public struct SensitiveDataRedaction: Sendable {
  private static let sensitiveKeyFragments: Set<String> = [
    "token",
    "secret",
    "password",
    "authorization",
    "apikey",
    "privatekey",
    "credential",
  ]

  public static func isSensitiveKey(_ key: String) -> Bool {
    let normalized = normalizeKey(key)
    return sensitiveKeyFragments.contains { normalized.contains($0) }
  }

  public static func redactAuthorization(in value: String, replacement: String) -> String {
    let headerPattern = #"(?i)(Authorization:\s*)(Bearer|Basic)\s+[A-Za-z0-9._~+\/=-]+"#
    let standalonePattern = #"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+\/=-]+"#
    let headerRedacted = replaceMatches(in: value, pattern: headerPattern, template: "$1\(replacement)")
    return replaceMatches(in: headerRedacted, pattern: standalonePattern, template: replacement)
  }

  public static func truncate(_ value: String, limit: Int, ellipsis: String) -> String {
    let clampedLimit = max(limit, 0)
    guard value.count > clampedLimit else { return value }
    return String(value.prefix(clampedLimit)) + ellipsis
  }

  private static func normalizeKey(_ key: String) -> String {
    key.lowercased().filter { character in
      !character.isWhitespace && character != "_" && character != "-" && character != "."
    }
  }

  private static func replaceMatches(in value: String, pattern: String, template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
      return value
    }
    let range = NSRange(value.startIndex..., in: value)
    return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: template)
  }
}
```

Update `IbudoStorage/Activity/ActivityEventRedactor.swift` so key and authorization redaction delegate to `SensitiveDataRedaction` while preserving Activity Event field limits and lowercase `[redacted]` replacement:

```swift
private static func isSecretMetadataKey(_ key: String) -> Bool {
  SensitiveDataRedaction.isSensitiveKey(key)
}

private func sanitizeAuthorizationSubstrings(_ value: String) -> String {
  SensitiveDataRedaction.redactAuthorization(in: value, replacement: "[redacted]")
}

private func truncate(_ value: String, limit: Int) -> String {
  SensitiveDataRedaction.truncate(value, limit: limit, ellipsis: "")
}
```

Create `IbudoDiagnostics/RuntimeTraceRedactor.swift`:

```swift
import Foundation
import IbudoCore

public struct RuntimeTraceRedactor: Sendable {
  private let limits: RuntimeTraceRedactionLimits
  public init(limits: RuntimeTraceRedactionLimits = .default) {
    self.limits = limits
  }

  public func sanitize(_ record: RuntimeTraceSpanRecord) throws -> RuntimeTraceSpanRecord {
    var attributes = sanitizedAttributes(record.attributes, maxBytes: limits.attributeJSONMaxBytes)
    let events = record.events.prefix(limits.eventCountLimit).map {
      RuntimeTraceEvent(
        name: truncate($0.name),
        occurredAt: $0.occurredAt,
        attributes: sanitizedAttributes($0.attributes, maxBytes: limits.eventAttributeJSONMaxBytes)
      )
    }
    let droppedEvents = record.events.count - events.count
    if droppedEvents > 0 {
      attributes["trace.events_dropped"] = .number(Double(droppedEvents))
    }

    return RuntimeTraceSpanRecord(
      name: truncate(record.name),
      category: record.category,
      context: record.context,
      startedAt: record.startedAt,
      endedAt: record.endedAt,
      status: record.status,
      attributes: attributes,
      events: events,
      error: record.error.map {
        RuntimeTraceError(
          summary: redactAuthorization(in: truncate($0.summary)),
          detail: $0.detail.map { redactAuthorization(in: truncate($0)) }
        )
      }
    )
  }

  private func sanitizedAttributes(
    _ attributes: [String: RuntimeTraceAttributeValue],
    maxBytes: Int
  ) -> [String: RuntimeTraceAttributeValue] {
    var sanitized = attributes.reduce(into: [String: RuntimeTraceAttributeValue]()) { result, pair in
      result[pair.key] = sanitizedValue(pair.value, key: pair.key)
    }

    if encodedByteCount(sanitized) > maxBytes {
      sanitized = ["trace.attributes_truncated": .bool(true)]
    }

    return sanitized
  }

  private func sanitizedValue(_ value: RuntimeTraceAttributeValue, key: String) -> RuntimeTraceAttributeValue {
    if isSecretKey(key) {
      return .string("[REDACTED]")
    }

    switch value {
    case .string(let string):
      return .string(redactAuthorization(in: truncate(string)))
    case .number, .bool, .null:
      return value
    }
  }

  private func isSecretKey(_ key: String) -> Bool {
    SensitiveDataRedaction.isSensitiveKey(key)
  }

  private func redactAuthorization(in string: String) -> String {
    SensitiveDataRedaction.redactAuthorization(in: string, replacement: "[REDACTED]")
  }

  private func truncate(_ string: String) -> String {
    SensitiveDataRedaction.truncate(string, limit: limits.stringValueMaxLength, ellipsis: "...")
  }

  private func encodedByteCount(_ attributes: [String: RuntimeTraceAttributeValue]) -> Int {
    let object = attributes.mapValues(Self.jsonValue)
    let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return data?.count ?? Int.max
  }

  static func jsonValue(_ value: RuntimeTraceAttributeValue) -> Any {
    switch value {
    case .string(let string):
      return string
    case .number(let number):
      return number
    case .bool(let bool):
      return bool
    case .null:
      return NSNull()
    }
  }
}
```

Create `IbudoDiagnostics/RuntimeTraceNDJSONEncoder.swift`:

```swift
import Foundation

public struct RuntimeTraceNDJSONEncoder: Sendable {
  private let isoFormatter: ISO8601DateFormatter

  public init() {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    self.isoFormatter = formatter
  }

  public func encodeLine(_ record: RuntimeTraceSpanRecord) throws -> String {
    var object: [String: Any] = [
      "name": record.name,
      "category": record.category.rawValue,
      "traceId": record.context.traceID,
      "spanId": record.context.spanID,
      "startedAt": isoFormatter.string(from: record.startedAt),
      "endedAt": isoFormatter.string(from: record.endedAt),
      "durationMs": record.durationMS,
      "status": record.status.rawValue,
      "attributes": record.attributes.mapValues(RuntimeTraceRedactor.jsonValue),
      "events": record.events.map(eventObject),
    ]
    if let parentSpanID = record.context.parentSpanID {
      object["parentSpanId"] = parentSpanID
    }
    if let error = record.error {
      object["error"] = ["summary": error.summary, "detail": error.detail ?? NSNull()]
    }

    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }

  private func eventObject(_ event: RuntimeTraceEvent) -> [String: Any] {
    [
      "name": event.name,
      "occurredAt": isoFormatter.string(from: event.occurredAt),
      "attributes": event.attributes.mapValues(RuntimeTraceRedactor.jsonValue),
    ]
  }
}
```

- [ ] **Step 7: Run the redaction and encoder tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-redaction-shared CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/SensitiveDataRedactionTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/RuntimeTraceRedactorTests -only-testing:IbudoTests/RuntimeTraceNDJSONEncoderTests
```

Expected: PASS.

---

### Task 3: Add Bounded Trace File Writer And Path Resolver

**Files:**

- Create: `IbudoDiagnostics/DiagnosticsPathResolver.swift`
- Create: `IbudoDiagnostics/RuntimeTraceFileWriter.swift`
- Test: `IbudoTests/Diagnostics/DiagnosticsPathResolverTests.swift`
- Test: `IbudoTests/Diagnostics/RuntimeTraceFileWriterTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing path resolver tests**

Create `IbudoTests/Diagnostics/DiagnosticsPathResolverTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class DiagnosticsPathResolverTests: XCTestCase {
  func testDefaultTracePathLivesUnderLibraryLogsIbudo() {
    let resolver = DiagnosticsPathResolver(homeDirectory: URL(fileURLWithPath: "/Users/example"))

    XCTAssertEqual(
      resolver.runtimeTraceURL.path,
      "/Users/example/Library/Logs/Ibudo/runtime.trace.ndjson"
    )
  }
}
```

- [ ] **Step 2: Write failing writer tests**

Create `IbudoTests/Diagnostics/RuntimeTraceFileWriterTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class RuntimeTraceFileWriterTests: XCTestCase {
  private var tempRoot: URL!

  override func setUpWithError() throws {
    tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempRoot)
  }

  func testCreatesDirectoryAndWritesLines() throws {
    let url = tempRoot.appendingPathComponent("Logs/Ibudo/runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(traceURL: url, limits: .default)

    writer.enqueue("{\"name\":\"one\"}")
    writer.flushForTesting()

    let contents = try String(contentsOf: url, encoding: .utf8)
    XCTAssertEqual(contents, "{\"name\":\"one\"}\n")
  }

  func testRotatesWhenActiveFileExceedsLimit() throws {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(activeFileMaxBytes: 24, pendingLineLimit: 10, rotatedFileHardLimit: 16)
    )

    writer.enqueue("{\"name\":\"one\"}")
    writer.enqueue("{\"name\":\"two\"}")
    writer.flushForTesting()

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
  }

  func testDropsPendingLinesAboveLimit() {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(activeFileMaxBytes: 1_024, pendingLineLimit: 2, rotatedFileHardLimit: 16)
    )
    writer.setFlushSuspendedForTesting(true)

    writer.enqueue("one")
    writer.enqueue("two")
    writer.enqueue("three")

    XCTAssertEqual(writer.backlogSnapshotForTesting().pending, 2)
    XCTAssertEqual(writer.backlogSnapshotForTesting().dropped, 1)
  }

  func testPrunesOldRotatedFilesByRetention() throws {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let oldURL = url.appendingPathExtension("1")
    try "old\n".write(to: oldURL, atomically: true, encoding: .utf8)
    let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldURL.path)

    let writer = RuntimeTraceFileWriter(traceURL: url, limits: .default)
    writer.prune(
      now: Date(timeIntervalSince1970: 1_800_000_000),
      policy: RuntimeTraceRetentionPolicy(retentionDays: 1)
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
  }
}
```

- [ ] **Step 3: Run the red tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-writer-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DiagnosticsPathResolverTests -only-testing:IbudoTests/RuntimeTraceFileWriterTests
```

Expected: FAIL because resolver and writer do not exist.

- [ ] **Step 4: Implement path resolver and writer**

Create `IbudoDiagnostics/DiagnosticsPathResolver.swift`:

```swift
import Foundation

public struct DiagnosticsPathResolver: Sendable {
  public let homeDirectory: URL

  public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
    self.homeDirectory = homeDirectory
  }

  public var runtimeTraceURL: URL {
    homeDirectory
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Logs", isDirectory: true)
      .appendingPathComponent("Ibudo", isDirectory: true)
      .appendingPathComponent("runtime.trace.ndjson")
  }
}
```

Create `IbudoDiagnostics/RuntimeTraceFileWriter.swift` with the same queue/backpressure shape as the cmux reference:

```swift
import Foundation
import OSLog

private let runtimeTraceFileWriterLogger = Logger(subsystem: "com.ibudo.app", category: "diagnostics")

public final class RuntimeTraceFileWriter: @unchecked Sendable {
  private static let queue = DispatchQueue(label: "com.ibudo.diagnostics.runtime-trace", qos: .utility)

  private let traceURL: URL
  private let limits: RuntimeTraceWriterLimits
  private let fileManager: FileManager
  private let lock = NSLock()
  private var pendingLines: [String] = []
  private var flushScheduled = false
  private var droppedLineCount = 0
  private var flushSuspendedForTesting = false

  public init(
    traceURL: URL,
    limits: RuntimeTraceWriterLimits = .default,
    fileManager: FileManager = .default
  ) {
    self.traceURL = traceURL
    self.limits = limits
    self.fileManager = fileManager
  }

  public func enqueue(_ line: String) {
    var shouldSchedule = false
    lock.lock()
    if pendingLines.count >= limits.pendingLineLimit {
      let removedCount = pendingLines.count - limits.pendingLineLimit + 1
      pendingLines.removeFirst(removedCount)
      droppedLineCount += removedCount
    }
    pendingLines.append(line)
    if flushSuspendedForTesting {
      lock.unlock()
      return
    }
    if !flushScheduled {
      flushScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in flushPendingLines() }
    }
  }

  public func flushForTesting() {
    scheduleFlushIfNeeded()
    Self.queue.sync {}
  }

  public func setFlushSuspendedForTesting(_ suspended: Bool) {
    lock.lock()
    flushSuspendedForTesting = suspended
    lock.unlock()
    if !suspended {
      scheduleFlushIfNeeded()
    }
  }

  public func backlogSnapshotForTesting() -> (pending: Int, dropped: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (pendingLines.count, droppedLineCount)
  }

  public func prune(now: Date = Date(), policy: RuntimeTraceRetentionPolicy) {
    do {
      let directory = traceURL.deletingLastPathComponent()
      let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        .filter { $0.lastPathComponent.hasPrefix(traceURL.lastPathComponent) && $0 != traceURL }
      let cutoff = now.addingTimeInterval(-Double(policy.retentionDays) * 24 * 60 * 60)
      let sorted = files.sorted { $0.lastPathComponent < $1.lastPathComponent }
      for file in sorted {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
        if modified < cutoff {
          try? fileManager.removeItem(at: file)
        }
      }
      let remaining = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix(traceURL.lastPathComponent) && $0 != traceURL }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
      for file in remaining.dropFirst(policy.rotatedFileHardLimit) {
        try? fileManager.removeItem(at: file)
      }
    } catch {
      runtimeTraceFileWriterLogger.warning("runtime_trace.prune.failed \(String(describing: error), privacy: .private)")
    }
  }

  private func scheduleFlushIfNeeded() {
    var shouldSchedule = false
    lock.lock()
    if !pendingLines.isEmpty, !flushScheduled, !flushSuspendedForTesting {
      flushScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in flushPendingLines() }
    }
  }

  private func flushPendingLines() {
    while true {
      let lines: [String]
      let dropped: Int
      lock.lock()
      if pendingLines.isEmpty {
        flushScheduled = false
        dropped = droppedLineCount
        droppedLineCount = 0
        lock.unlock()
        if dropped > 0 {
          runtimeTraceFileWriterLogger.warning("runtime_trace.lines_dropped count=\(dropped, privacy: .public)")
        }
        return
      }
      lines = pendingLines
      pendingLines.removeAll(keepingCapacity: true)
      lock.unlock()
      append(lines)
    }
  }

  private func append(_ lines: [String]) {
    do {
      try fileManager.createDirectory(at: traceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !fileManager.fileExists(atPath: traceURL.path) {
        _ = fileManager.createFile(atPath: traceURL.path, contents: nil)
      }
      var handle = try FileHandle(forWritingTo: traceURL)
      defer { try? handle.close() }
      try handle.seekToEnd()
      var currentSize = fileSize(at: traceURL)
      for line in lines {
        let data = Data((line + "\n").utf8)
        if currentSize + UInt64(data.count) > UInt64(limits.activeFileMaxBytes) {
          try handle.close()
          try rotate()
          handle = try FileHandle(forWritingTo: traceURL)
          currentSize = 0
        }
        try handle.write(contentsOf: data)
        currentSize += UInt64(data.count)
      }
    } catch {
      runtimeTraceFileWriterLogger.warning("runtime_trace.write.failed \(String(describing: error), privacy: .private)")
    }
  }

  private func rotate() throws {
    let rotatedURL = traceURL.appendingPathExtension("1")
    if fileManager.fileExists(atPath: rotatedURL.path) {
      try fileManager.removeItem(at: rotatedURL)
    }
    if fileManager.fileExists(atPath: traceURL.path) {
      try fileManager.moveItem(at: traceURL, to: rotatedURL)
    }
    _ = fileManager.createFile(atPath: traceURL.path, contents: nil)
  }

  private func fileSize(at url: URL) -> UInt64 {
    guard let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
      return 0
    }
    return size.uint64Value
  }
}
```

- [ ] **Step 5: Run writer tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-writer-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DiagnosticsPathResolverTests -only-testing:IbudoTests/RuntimeTraceFileWriterTests
```

Expected: PASS.

---

### Task 4: Add Runtime Trace Recorder

**Files:**

- Create: `IbudoDiagnostics/RuntimeTraceRecorder.swift`
- Test: `IbudoTests/Diagnostics/RuntimeTraceRecorderTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing recorder tests**

Create `IbudoTests/Diagnostics/RuntimeTraceRecorderTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class RuntimeTraceRecorderTests: XCTestCase {
  func testFinishingSpanWritesSanitizedNDJSONLine() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    let span = recorder.startSpan(name: "action.dispatch", category: .action)
    span.addEvent(name: "activity_event.appended", attributes: ["token": .string("secret")])
    span.finish(status: .succeeded, attributes: ["action.id": .string("terminal.clear")])

    let line = try XCTUnwrap(sink.lines.first)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    XCTAssertEqual(object["name"] as? String, "action.dispatch")
    XCTAssertEqual(object["status"] as? String, "succeeded")
  }

  func testChildSpanUsesParentTraceID() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let parent = recorder.startSpan(name: "startup.runtime", category: .startup)
    let child = recorder.startSpan(name: "action.dispatch", category: .action, parent: parent.context)

    XCTAssertEqual(parent.context.traceID, child.context.traceID)
    XCTAssertEqual(child.context.parentSpanID, parent.context.spanID)
  }

  func testWithSpanRecordsFailure() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    XCTAssertThrowsError(
      try recorder.withSpan(name: "startup.storage", category: .startup) {
        throw SampleError.storage
      }
    )

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"failed\"") == true)
    XCTAssertTrue(sink.lines.first?.contains("SampleError.storage") == true)
  }

  func testCancelRecordsCancelledStatus() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(name: "async.git_refresh", category: .asyncService)

    span.cancel(attributes: ["task.id": .string("task-1")])

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  func testWithSpanRecordsCancellation() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    XCTAssertThrowsError(
      try recorder.withSpan(name: "async.git_refresh", category: .asyncService) {
        throw CancellationError()
      }
    )

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }
}

private enum SampleError: Error {
  case storage
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

- [ ] **Step 2: Run the red test**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-recorder-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceRecorderTests
```

Expected: FAIL because `RuntimeTraceRecorder` does not exist.

- [ ] **Step 3: Implement runtime trace recorder**

Create `IbudoDiagnostics/RuntimeTraceRecorder.swift`:

`withSpan` should record `.succeeded` for normal completion, `.failed` for non-cancellation thrown errors, and `.cancelled` for `CancellationError`, then rethrow.

```swift
import Foundation

public final class RuntimeTraceRecorder: @unchecked Sendable {
  private let idGenerator: RuntimeTraceIDGenerator
  private let redactor: RuntimeTraceRedactor
  private let encoder: RuntimeTraceNDJSONEncoder
  private let lineSink: @Sendable (String) -> Void

  public init(
    idGenerator: RuntimeTraceIDGenerator = RuntimeTraceIDGenerator(),
    redactor: RuntimeTraceRedactor = RuntimeTraceRedactor(),
    encoder: RuntimeTraceNDJSONEncoder = RuntimeTraceNDJSONEncoder(),
    lineSink: @escaping @Sendable (String) -> Void
  ) {
    self.idGenerator = idGenerator
    self.redactor = redactor
    self.encoder = encoder
    self.lineSink = lineSink
  }

  public convenience init(writer: RuntimeTraceFileWriter) {
    self.init(lineSink: { writer.enqueue($0) })
  }

  public func startSpan(
    name: String,
    category: RuntimeTraceCategory,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    parent: RuntimeTraceContext? = nil,
    startedAt: Date = Date()
  ) -> RuntimeTraceSpan {
    let context = parent?.child(spanID: idGenerator.makeSpanID())
      ?? RuntimeTraceContext(traceID: idGenerator.makeTraceID(), spanID: idGenerator.makeSpanID())
    return RuntimeTraceSpan(
      name: name,
      category: category,
      context: context,
      startedAt: startedAt,
      initialAttributes: attributes,
      finish: { [weak self] record in
        self?.recordCompletedSpan(record)
      }
    )
  }

  public func recordCompletedSpan(_ record: RuntimeTraceSpanRecord) {
    do {
      let sanitized = try redactor.sanitize(record)
      let line = try encoder.encodeLine(sanitized)
      lineSink(line)
    } catch {
      let fallback = """
      {"name":"runtime_trace.encode_failed","category":"diagnostics","traceId":"\(record.context.traceID)","spanId":"\(record.context.spanID)","status":"failed","durationMs":0,"attributes":{},"events":[]}
      """
      lineSink(fallback)
    }
  }

  public func withSpan<Result>(
    name: String,
    category: RuntimeTraceCategory,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    parent: RuntimeTraceContext? = nil,
    operation: () throws -> Result
  ) throws -> Result {
    let span = startSpan(name: name, category: category, attributes: attributes, parent: parent)
    do {
      let result = try operation()
      span.finish(status: .succeeded)
      return result
    } catch {
      span.fail(error)
      throw error
    }
  }
}

public final class RuntimeTraceSpan: @unchecked Sendable {
  public let context: RuntimeTraceContext
  private let name: String
  private let category: RuntimeTraceCategory
  private let startedAt: Date
  private let finishRecord: @Sendable (RuntimeTraceSpanRecord) -> Void
  private let lock = NSLock()
  private var attributes: [String: RuntimeTraceAttributeValue]
  private var events: [RuntimeTraceEvent] = []
  private var isFinished = false

  init(
    name: String,
    category: RuntimeTraceCategory,
    context: RuntimeTraceContext,
    startedAt: Date,
    initialAttributes: [String: RuntimeTraceAttributeValue],
    finish: @escaping @Sendable (RuntimeTraceSpanRecord) -> Void
  ) {
    self.name = name
    self.category = category
    self.context = context
    self.startedAt = startedAt
    self.attributes = initialAttributes
    self.finishRecord = finish
  }

  public func addEvent(
    name: String,
    occurredAt: Date = Date(),
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    lock.lock()
    events.append(RuntimeTraceEvent(name: name, occurredAt: occurredAt, attributes: attributes))
    lock.unlock()
  }

  public func finish(
    status: RuntimeTraceStatus,
    attributes finishAttributes: [String: RuntimeTraceAttributeValue] = [:],
    endedAt: Date = Date()
  ) {
    complete(status: status, attributes: finishAttributes, error: nil, endedAt: endedAt)
  }

  public func fail(
    _ error: Error,
    attributes finishAttributes: [String: RuntimeTraceAttributeValue] = [:],
    endedAt: Date = Date()
  ) {
    complete(
      status: .failed,
      attributes: finishAttributes,
      error: RuntimeTraceError(summary: String(describing: error), detail: nil),
      endedAt: endedAt
    )
  }

  public func cancel(
    attributes finishAttributes: [String: RuntimeTraceAttributeValue] = [:],
    endedAt: Date = Date()
  ) {
    complete(status: .cancelled, attributes: finishAttributes, error: nil, endedAt: endedAt)
  }

  private func complete(
    status: RuntimeTraceStatus,
    attributes finishAttributes: [String: RuntimeTraceAttributeValue],
    error: RuntimeTraceError?,
    endedAt: Date
  ) {
    let record: RuntimeTraceSpanRecord?
    lock.lock()
    if isFinished {
      record = nil
    } else {
      isFinished = true
      for (key, value) in finishAttributes {
        attributes[key] = value
      }
      record = RuntimeTraceSpanRecord(
        name: name,
        category: category,
        context: context,
        startedAt: startedAt,
        endedAt: endedAt,
        status: status,
        attributes: attributes,
        events: events,
        error: error
      )
    }
    lock.unlock()

    if let record {
      finishRecord(record)
    }
  }
}
```

- [ ] **Step 4: Run recorder tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-recorder-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceRecorderTests
```

Expected: PASS.

---

### Task 5: Add Lifecycle And Startup Trace Wiring

**Files:**

- Create: `Ibudo/DiagnosticLifecycleRecorder.swift`
- Modify: `Ibudo/ConfigurationLaunchBootstrap.swift`
- Modify: `Ibudo/StorageLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/Diagnostics/DiagnosticLifecycleRecorderTests.swift`
- Test: `IbudoTests/ConfigurationLaunchBootstrapTests.swift`
- Test: `IbudoTests/StorageLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing lifecycle bridge test**

Create `IbudoTests/Diagnostics/DiagnosticLifecycleRecorderTests.swift`:

```swift
import IbudoAppShell
import IbudoDiagnostics
import XCTest

@testable import Ibudo

final class DiagnosticLifecycleRecorderTests: XCTestCase {
  func testLifecycleRecorderWritesExpectedTraceSpan() throws {
    let sink = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

    recorder.record(.configurationBootstrapLoaded("state=loaded diagnostics=0"))

    let line = try XCTUnwrap(sink.lines.first)
    XCTAssertTrue(line.contains("\"name\":\"lifecycle.configuration.bootstrap.loaded\""))
    XCTAssertTrue(line.contains("\"category\":\"startup\""))
  }
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

- [ ] **Step 2: Add startup tracing expectations to existing launch tests**

In `IbudoTests/RuntimeLaunchBootstrapTests.swift`, add:

```swift
func testRuntimeRetainsRuntimeTraceRecorder() throws {
  let database = try Self.migratedDatabase()
  let traceRecorder = RuntimeTraceRecorder(lineSink: { _ in })

  let runtime = try RuntimeLaunchBootstrap.runtime(
    configuration: nil,
    database: database,
    runtimeTraceRecorder: traceRecorder
  )

  XCTAssertTrue(runtime.runtimeTraceRecorder === traceRecorder)
}
```

In `IbudoTests/ConfigurationLaunchBootstrapTests.swift`, add:

```swift
func testBootstrapLifecycleRecorderWritesStartupTrace() throws {
  let sink = InMemoryTraceLineSink()
  let traceRecorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
  let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

  ConfigurationLaunchBootstrap.bootstrap(
    load: { self.bootstrapResult(diagnostics: []) },
    recorder: recorder
  )

  XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
  XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.configuration.bootstrap.loaded") })
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

In `IbudoTests/StorageLaunchBootstrapTests.swift`, add:

```swift
func testStorageLifecycleRecorderWritesStartupTrace() {
  let sink = InMemoryTraceLineSink()
  let traceRecorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
  let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)
  let summary = DatabaseSummary(
    databaseURL: URL(fileURLWithPath: "/tmp/ibudo.sqlite"),
    schemaVersion: 1,
    appliedMigrationVersions: [1],
    pendingMigrationVersions: [],
    rowCounts: ["schema_migrations": 1],
    recoveryState: .opened
  )

  recorder.record(.storageBootstrapOpened(StorageLaunchBootstrap.summaryDetail(summary)))

  XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
  XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.storage.bootstrap") })
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

In `IbudoTests/CommandRoutingLaunchBootstrapTests.swift`, add:

```swift
func testCommandRoutingLifecycleRecorderWritesStartupTrace() {
  let sink = InMemoryTraceLineSink()
  let traceRecorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
  let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

  recorder.record(.warning("command_routing.shortcut.invalid action_id=missing.action"))

  XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
  XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.warning") })
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
```

- [ ] **Step 3: Run the red startup tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-startup-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests -only-testing:IbudoTests/StorageLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: FAIL because launch code does not retain or use a runtime trace recorder.

- [ ] **Step 4: Implement lifecycle bridge and launch retention**

Create `Ibudo/DiagnosticLifecycleRecorder.swift`:

```swift
import Foundation
import IbudoAppShell
import IbudoDiagnostics
import OSLog

private let diagnosticLifecycleLogger = Logger(subsystem: "com.ibudo.app", category: "lifecycle")

final class DiagnosticLifecycleRecorder: AppLifecycleRecording, @unchecked Sendable {
  private let traceRecorder: RuntimeTraceRecorder?

  init(traceRecorder: RuntimeTraceRecorder?) {
    self.traceRecorder = traceRecorder
  }

  func record(_ event: LifecycleEvent) {
    diagnosticLifecycleLogger.info("\(event.message, privacy: .public)")
    guard let traceRecorder else { return }
    let span = traceRecorder.startSpan(
      name: traceName(for: event),
      category: .startup,
      attributes: ["lifecycle.message": .string(event.message)]
    )
    span.finish(status: status(for: event))
  }

  private func traceName(for event: LifecycleEvent) -> String {
    switch event {
    case .configurationBootstrapLoaded, .configurationBootstrapWarning:
      return "lifecycle.configuration.bootstrap.loaded"
    case .storageBootstrapOpened, .storageBootstrapRecovered, .storageBootstrapFailed:
      return "lifecycle.storage.bootstrap"
    case .appDidFinishLaunching:
      return "lifecycle.app.did_finish_launching"
    case .mainWindowDidClose:
      return "lifecycle.window.main.did_close"
    case .appWillTerminate:
      return "lifecycle.app.will_terminate"
    case .warning:
      return "lifecycle.warning"
    }
  }

  private func status(for event: LifecycleEvent) -> RuntimeTraceStatus {
    switch event {
    case .storageBootstrapFailed:
      return .failed
    default:
      return .succeeded
    }
  }
}
```

Modify `Ibudo/RuntimeLaunchBootstrap.swift`:

```swift
import IbudoDiagnostics

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let commandRoutingRuntime: CommandRoutingRuntime
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController

  init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    commandRoutingRuntime: CommandRoutingRuntime,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
  }
}
```

Add a `runtimeTraceRecorder` parameter to `RuntimeLaunchBootstrap.runtime(...)`:

```swift
runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
```

Create a default recorder when one is not supplied:

```swift
let traceWriter = RuntimeTraceFileWriter(
  traceURL: DiagnosticsPathResolver().runtimeTraceURL
)
let runtimeTraceRecorder = runtimeTraceRecorder ?? RuntimeTraceRecorder(writer: traceWriter)
```

Wrap runtime and command-routing bootstrap with `runtimeTraceRecorder.withSpan(...)` using names `startup.runtime` and `startup.command_routing`.

Modify `Ibudo/IbudoApp.swift` so app startup creates:

```swift
let traceWriter = RuntimeTraceFileWriter(
  traceURL: DiagnosticsPathResolver().runtimeTraceURL
)
let runtimeTraceRecorder = RuntimeTraceRecorder(writer: traceWriter)
let lifecycleRecorder = DiagnosticLifecycleRecorder(traceRecorder: runtimeTraceRecorder)
```

Pass `lifecycleRecorder` into `ConfigurationLaunchBootstrap.bootstrap(...)`, `StorageLaunchBootstrap.bootstrap(...)`, `CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(...)`, and any `ActivityLaunchRecorder.recordStartup(...)` failure path that still needs lifecycle fallback logging. Pass `runtimeTraceRecorder` into `RuntimeLaunchBootstrap.runtime(...)`.

- [ ] **Step 5: Run startup trace tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-startup-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests -only-testing:IbudoTests/StorageLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Expected: PASS.

---

### Task 6: Correlate Action Dispatch Traces With Activity Events

**Files:**

- Modify: `Ibudo/ActivityLaunchRecorder.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Test: `IbudoTests/ActivityLaunchRecorderTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift`

- [ ] **Step 1: Write failing correlation tests**

In `IbudoTests/ActivityLaunchRecorderTests.swift`, add:

```swift
func testDispatchFailureDraftCarriesTraceContext() {
  let traceContext = RuntimeTraceContext(traceID: "trace-1", spanID: "span-1")
  let failure = ActionDispatchFailure(
    message: "No terminal",
    diagnostic: ActionDispatchDiagnostic(
      actionID: "terminal.clear",
      domain: .terminal,
      severity: .error,
      recovery: .needsUserAction,
      message: "No focused terminal pane is available.",
      diagnosticCode: "missing_terminal_pane"
    )
  )

  let draft = ActivityLaunchRecorder.draft(
    for: failure,
    context: ActionContextSnapshot(),
    traceContext: traceContext
  )

  XCTAssertEqual(draft.traceID, "trace-1")
  XCTAssertEqual(draft.spanID, "span-1")
}
```

In `IbudoTests/RuntimeLaunchBootstrapTests.swift`, add a dispatch test that uses the runtime palette dispatch path, records a failed action, then reads the latest Activity Event and asserts `traceID` and `spanID` are non-nil.

- [ ] **Step 2: Run the red correlation tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-correlation-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: FAIL because activity draft helpers do not accept trace context.

- [ ] **Step 3: Add trace context to activity launch recorder**

Modify `Ibudo/ActivityLaunchRecorder.swift`:

```swift
import IbudoDiagnostics
```

Add optional `traceContext` parameters to draft helpers that are produced from traced flows:

```swift
traceContext: RuntimeTraceContext? = nil
```

Pass through:

```swift
traceID: traceContext?.traceID,
spanID: traceContext?.spanID
```

Update `record(...)`:

```swift
static func record(
  _ result: ActionDispatchResult,
  request: ActionRequest,
  context: ActionContextSnapshot,
  store: ActivityEventStore,
  traceContext: RuntimeTraceContext? = nil,
  recorder: AppLifecycleRecording = AppLifecycleLogger.shared
)
```

Use `traceContext` when building failed, unavailable, and confirmation-required drafts.

- [ ] **Step 4: Wrap action dispatch with `action.dispatch` span**

Modify the command palette dispatch closure in `RuntimeLaunchBootstrap.runtime(...)`:

```swift
let span = runtimeTraceRecorder.startSpan(
  name: "action.dispatch",
  category: .action,
  attributes: [
    "action.id": .string(request.id.rawValue),
    "action.source": .string("command_palette"),
  ]
)
let result = commandRoutingRuntime.dispatcher.dispatch(request, context: context)
span.finish(status: RuntimeLaunchBootstrap.traceStatus(for: result), attributes: traceAttributes(for: result))
ActivityLaunchRecorder.record(
  result,
  request: request,
  context: context,
  store: activityEventStore,
  traceContext: span.context
)
return result
```

Add helpers:

```swift
private static func traceStatus(for result: ActionDispatchResult) -> RuntimeTraceStatus {
  switch result {
  case .succeeded:
    return .succeeded
  case .failed, .unavailable, .requiresConfirmation:
    return .failed
  }
}

private static func traceAttributes(for result: ActionDispatchResult) -> [String: RuntimeTraceAttributeValue] {
  switch result {
  case .succeeded:
    return ["action.result": .string("succeeded")]
  case .failed(let failure):
    return [
      "action.result": .string("failed"),
      "diagnostic.code": .string(failure.diagnostic.diagnosticCode),
    ]
  case .unavailable(let unavailable):
    return [
      "action.result": .string("unavailable"),
      "diagnostic.code": .string(unavailable.diagnosticCode),
    ]
  case .requiresConfirmation:
    return [
      "action.result": .string("requires_confirmation"),
      "diagnostic.code": .string("requires_confirmation"),
    ]
  }
}
```

- [ ] **Step 5: Run correlation tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-correlation-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Expected: PASS.

---

### Task 7: Add Pane, Async Service, And External Operation Recorder APIs

**Files:**

- Create: `IbudoDiagnostics/PaneLifecycleTraceRecorder.swift`
- Create: `IbudoDiagnostics/AsyncServiceTraceRecorder.swift`
- Create: `IbudoDiagnostics/ExternalOperationTraceRecorder.swift`
- Test: `IbudoTests/Diagnostics/PaneLifecycleTraceRecorderTests.swift`
- Test: `IbudoTests/Diagnostics/AsyncServiceTraceRecorderTests.swift`
- Test: `IbudoTests/Diagnostics/ExternalOperationTraceRecorderTests.swift`
- Modify: `Ibudo.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write failing producer helper tests**

Create `IbudoTests/Diagnostics/PaneLifecycleTraceRecorderTests.swift`:

```swift
import IbudoCore
import IbudoDiagnostics
import XCTest

final class PaneLifecycleTraceRecorderTests: XCTestCase {
  func testRecordsPaneSurfaceFailureSpan() {
    let sink = InMemoryTraceLineSink()
    let recorder = PaneLifecycleTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))

    recorder.recordSurfaceFailed(
      paneID: "pane-1",
      paneKind: .terminal,
      diagnosticCode: "surface_create_failed",
      message: "Surface failed"
    )

    XCTAssertTrue(sink.lines.first?.contains("\"name\":\"pane.lifecycle.surface_failed\"") == true)
    XCTAssertTrue(sink.lines.first?.contains("surface_create_failed") == true)
  }
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []
  func enqueue(_ line: String) { lines.append(line) }
}
```

Create `IbudoTests/Diagnostics/AsyncServiceTraceRecorderTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class AsyncServiceTraceRecorderTests: XCTestCase {
  func testRecordsStaleResultDiscardEvent() {
    let sink = InMemoryTraceLineSink()
    let recorder = AsyncServiceTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = recorder.startServiceSpan(name: "git.status.refresh", taskID: "task-1")

    recorder.recordStaleResultDiscarded(span: span, reason: "focus_changed")
    span.finish(status: .cancelled)

    XCTAssertTrue(sink.lines.first?.contains("async_service.stale_result_discarded") == true)
    XCTAssertTrue(sink.lines.first?.contains("focus_changed") == true)
  }
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []
  func enqueue(_ line: String) { lines.append(line) }
}
```

Create `IbudoTests/Diagnostics/ExternalOperationTraceRecorderTests.swift`:

```swift
import IbudoDiagnostics
import XCTest

final class ExternalOperationTraceRecorderTests: XCTestCase {
  func testRecordsExternalOperationFailure() {
    let sink = InMemoryTraceLineSink()
    let recorder = ExternalOperationTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))

    recorder.recordFailure(
      operation: "git.fetch",
      category: .git,
      scopeID: "/Users/asyl/Documents/ibudo",
      diagnosticCode: "git_fetch_failed",
      message: "fetch failed"
    )

    XCTAssertTrue(sink.lines.first?.contains("\"name\":\"external.git.fetch\"") == true)
    XCTAssertTrue(sink.lines.first?.contains("git_fetch_failed") == true)
  }
}

private final class InMemoryTraceLineSink {
  private(set) var lines: [String] = []
  func enqueue(_ line: String) { lines.append(line) }
}
```

- [ ] **Step 2: Run the red helper tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-producers-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/AsyncServiceTraceRecorderTests -only-testing:IbudoTests/ExternalOperationTraceRecorderTests
```

Expected: FAIL because helper recorders do not exist.

- [ ] **Step 3: Implement producer helper APIs**

Create `IbudoDiagnostics/PaneLifecycleTraceRecorder.swift`:

```swift
import Foundation
import IbudoCore

public struct PaneLifecycleTraceRecorder: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func recordSurfaceFailed(
    paneID: PaneContentID,
    paneKind: PaneKind,
    diagnosticCode: String,
    message: String
  ) {
    let span = traceRecorder.startSpan(
      name: "pane.lifecycle.surface_failed",
      category: .paneLifecycle,
      attributes: [
        "pane.id": .string(paneID.rawValue),
        "pane.kind": .string(paneKind.rawValue),
        "diagnostic.code": .string(diagnosticCode),
        "failure.message": .string(message),
      ]
    )
    span.finish(status: .failed)
  }
}
```

Create `IbudoDiagnostics/AsyncServiceTraceRecorder.swift`:

```swift
import Foundation

public struct AsyncServiceTraceRecorder: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func startServiceSpan(
    name: String,
    taskID: String,
    parent: RuntimeTraceContext? = nil
  ) -> RuntimeTraceSpan {
    traceRecorder.startSpan(
      name: "async.\(name)",
      category: .asyncService,
      attributes: ["task.id": .string(taskID)],
      parent: parent
    )
  }

  public func recordStaleResultDiscarded(span: RuntimeTraceSpan, reason: String) {
    span.addEvent(
      name: "async_service.stale_result_discarded",
      attributes: ["reason": .string(reason)]
    )
  }
}
```

Create `IbudoDiagnostics/ExternalOperationTraceRecorder.swift`:

```swift
import Foundation
import IbudoCore

public struct ExternalOperationTraceRecorder: Sendable {
  public enum OperationCategory: String, Sendable {
    case git
    case github
    case ssh
    case fileTree = "file_tree"
    case browser
  }

  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func recordFailure(
    operation: String,
    category: OperationCategory,
    scopeID: String,
    diagnosticCode: String,
    message: String
  ) {
    let span = traceRecorder.startSpan(
      name: "external.\(operation)",
      category: .externalOperation,
      attributes: [
        "operation.category": .string(category.rawValue),
        "operation.scope_id": .string(scopeID),
        "diagnostic.code": .string(diagnosticCode),
        "failure.message": .string(message),
      ]
    )
    span.finish(status: .failed)
  }
}
```

- [ ] **Step 4: Run helper tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-producers-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/AsyncServiceTraceRecorderTests -only-testing:IbudoTests/ExternalOperationTraceRecorderTests
```

Expected: PASS.

---

### Task 8: Completion Evidence And Verification

**Files:**

- Create: `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

- [ ] **Step 1: Run focused diagnostics tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceContractTests -only-testing:IbudoTests/RuntimeTraceRedactorTests -only-testing:IbudoTests/RuntimeTraceNDJSONEncoderTests -only-testing:IbudoTests/RuntimeTraceFileWriterTests -only-testing:IbudoTests/RuntimeTraceRecorderTests -only-testing:IbudoTests/DiagnosticsPathResolverTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/AsyncServiceTraceRecorderTests -only-testing:IbudoTests/ExternalOperationTraceRecorderTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Expected: PASS.

- [ ] **Step 2: Run full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS. If sandboxed XCTest launch fails before tests connect, rerun the same command outside the sandbox with escalation and record that reason in completion evidence.

- [ ] **Step 3: Run lint and diff hygiene**

Run:

```bash
just lint
```

Expected: PASS or the same known non-serious SwiftLint warnings already accepted by the project.

Run:

```bash
git diff --check
```

Expected: no output.

- [ ] **Step 4: Write completion evidence**

Create `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-completion.md`:

```markdown
# activity-diagnostics.02 Completion Evidence

Date: 2026-06-05

Implemented `activity-diagnostics.02: Runtime Trace And Log Policy`.

## Scope Completed

- Added `IbudoDiagnostics` runtime trace contracts, ID generation, redaction, NDJSON encoding, bounded file writing, and recorder APIs.
- Added local runtime trace files under `~/Library/Logs/Ibudo/runtime.trace.ndjson`.
- Added size rotation, pending queue bounds, retention pruning, and deterministic writer tests.
- Added OSLog-backed lifecycle bridge with runtime trace spans.
- Added startup trace wiring for configuration, storage, runtime, and command routing.
- Added action dispatch trace spans and Activity Event correlation through `traceID` and `spanID`.
- Added pane lifecycle, async service, and external operation recorder APIs for future runtime tasks.
- Kept diagnostics panel UI, export archive, CLI diagnostics, notifications, terminal runtime, Git runtime, SSH runtime, and browser runtime out of scope.

## Verification

Focused diagnostics tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceContractTests -only-testing:IbudoTests/RuntimeTraceRedactorTests -only-testing:IbudoTests/RuntimeTraceNDJSONEncoderTests -only-testing:IbudoTests/RuntimeTraceFileWriterTests -only-testing:IbudoTests/RuntimeTraceRecorderTests -only-testing:IbudoTests/DiagnosticsPathResolverTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/AsyncServiceTraceRecorderTests -only-testing:IbudoTests/ExternalOperationTraceRecorderTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests
```

Full test suite passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Lint passed:

```sh
just lint
```

Diff hygiene passed:

```sh
git diff --check
```

## Residual Risk

- Trace rotation uses a simple numbered active-file rotation. This is enough for bounded local diagnostics and can be expanded when diagnostics export or CLI inspection ships.
```

In `docs/specs/2026-06-02-ibudo-task-completion.md`, mark `activity-diagnostics.02` complete using the same format as existing completed task entries.

- [ ] **Step 5: Final status check**

Run:

```bash
git status --short
```

Expected: only files intentionally created or modified for `activity-diagnostics.02`.
