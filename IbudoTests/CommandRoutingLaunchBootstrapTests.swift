import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

@MainActor
final class CommandRoutingLaunchBootstrapTests: XCTestCase {
  func testDispatchFailureRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .failed(
        ActionDispatchFailure(
          message: "Unknown action",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "missing.action",
            domain: .system,
            severity: .error,
            recovery: .needsUserAction,
            message: "Unknown action",
            diagnosticCode: "unknown_action"
          )
        )
      ),
      request: ActionRequest(id: "missing.action"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.failed")
    XCTAssertEqual(recordedDrafts[0].actionID, "missing.action")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "unknown_action")
  }

  func testDispatchUnavailableRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .unavailable(
        ActionUnavailable(reason: "Feature unavailable", diagnosticCode: "feature_unavailable")
      ),
      request: ActionRequest(id: "settings.open"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.unavailable")
    XCTAssertEqual(recordedDrafts[0].actionID, "settings.open")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "feature_unavailable")
  }

  func testDispatchRequiresConfirmationRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .requiresConfirmation(
        ActionConfirmationPrompt(title: "Discard changes?", message: "Continue?", destructive: true)
      ),
      request: ActionRequest(id: "git.discard_selected"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.requires_confirmation")
    XCTAssertEqual(recordedDrafts[0].actionID, "git.discard_selected")
    XCTAssertEqual(recordedDrafts[0].summary, "Discard changes?")
    XCTAssertEqual(recordedDrafts[0].message, "Continue?")
  }

  func testBuildsRuntimeFromValidConfiguration() throws {
    let result = bootstrapResult(keymap: .defaults)

    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: result)

    XCTAssertNotNil(runtime.router as ShortcutRouter?)
    XCTAssertEqual(runtime.diagnostics, [])
  }

  func testRuntimeReportsInvalidShortcutDiagnostics() throws {
    let shortcut = Shortcut("cmd-y")
    let result = bootstrapResult(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: shortcut,
          value: .action("missing.action", payload: [:])
        )
      ]))

    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: result)

    XCTAssertEqual(runtime.diagnostics.count, 1)
    XCTAssertEqual(
      runtime.router.route(
        ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
        context: .workspace
      ),
      .appKitPassthrough
    )
  }

  func testRuntimeRecordsShortcutDiagnosticsAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let shortcut = Shortcut("cmd-y")
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .workspace,
        shortcut: shortcut,
        value: .action("missing.action", payload: [:])
      )
    ])

    let runtime = CommandRoutingLaunchBootstrap.runtime(
      load: {
        try CommandRoutingLaunchBootstrap.runtime(
          configuration: bootstrapResult(keymap: keymap))
      },
      recorder: recorder
    )

    XCTAssertNotNil(runtime)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.shortcut.invalid action_id=missing.action "
            + "context=Workspace shortcut=cmd-y diagnostic_code=unknown_action_id"
        )
      ]
    )
  }

  func testRuntimeRecordsShortcutConflictDiagnosticsAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .workspace,
        shortcut: Shortcut("cmd-k"),
        value: .action("command_palette.open", payload: [:])
      ),
      KeymapBinding(
        context: .terminalPane,
        shortcut: Shortcut("cmd-k"),
        value: .action("terminal.clear", payload: [:])
      ),
    ])

    let runtime = CommandRoutingLaunchBootstrap.runtime(
      load: {
        try CommandRoutingLaunchBootstrap.runtime(
          configuration: bootstrapResult(keymap: keymap))
      },
      recorder: recorder
    )

    XCTAssertNotNil(runtime)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.shortcut.conflict shortcut=cmd-k "
            + "left_context=Workspace right_context=TerminalPane "
            + "left_action_id=command_palette.open right_action_id=terminal.clear"
        )
      ]
    )
  }

  func testCommandRoutingLifecycleRecorderWritesStartupTrace() {
    let sink = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { sink.enqueue($0) })
    let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)

    recorder.record(.warning("command_routing.shortcut.invalid action_id=missing.action"))

    XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
    XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.warning") })
  }

  func testRuntimeRecordsWarningForBuildFailure() {
    let recorder = InMemoryLifecycleRecorder()

    let runtime = CommandRoutingLaunchBootstrap.runtime(
      load: {
        throw NSError(domain: "com.example.routing failure", code: 9)
      },
      recorder: recorder
    )

    XCTAssertNil(runtime)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.bootstrap.failed error_domain=com.example.routing_failure error_code=9"
        )
      ]
    )
  }

  func testShortcutDispatchRecordsActionDispatchTrace() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let previousActionContext = AppShellRouteContextProvider.currentActionContext
    AppShellRouteContextProvider.currentActionContext = {
      self.defaultShellActionContext()
    }

    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .unavailable(
            ActionUnavailable(reason: "Missing UI", diagnosticCode: "missing_command_palette_ui")
          )
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      )
    )
    defer {
      AppShellRouteContextProvider.currentActionContext = previousActionContext
    }
    let lines = InMemoryTraceLineSink()
    let store = CommandRoutingMonitorStore()
    let activityStore = ActivityEventStore(database: database)
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: activityStore,
          traceContext: traceContext
        )
      }
    )

    let decision = createdMonitor?.route(
      event: keyEvent(characters: "p", modifierFlags: [.command], keyCode: 35),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    )

    XCTAssertEqual(
      decision,
      .dispatch(ActionRequest(id: "command_palette.open"), defaultShellActionContext())
    )

    let events = try activityStore.recent(limit: 10)
    let event = try XCTUnwrap(
      events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])

    XCTAssertEqual(attributes["action.source"] as? String, "shortcut")
    XCTAssertEqual(attributes["action.id"] as? String, "command_palette.open")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_command_palette_ui")
    XCTAssertEqual(event.draft.traceID, dispatchRecord["traceId"] as? String)
    XCTAssertEqual(event.draft.spanID, dispatchRecord["spanId"] as? String)
  }

  func testShortcutDispatchAppendFailureRecordsActivityEventAppendFailedEvent() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .unavailable(
            ActionUnavailable(reason: "Missing UI", diagnosticCode: "missing_command_palette_ui")
          )
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      )
    )
    let lines = InMemoryTraceLineSink()
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?
    let failure = StubFailure.generic

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in failure }
    )

    _ = createdMonitor?.route(
      event: keyEvent(characters: "p", modifierFlags: [.command], keyCode: 35),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let events = try XCTUnwrap(dispatchRecord["events"] as? [[String: Any]])
    XCTAssertTrue(events.contains { $0["name"] as? String == "activity_event.append.failed" })
  }

  private func bootstrapResult(keymap: IbudoKeymap) -> ConfigurationBootstrapResult {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    return ConfigurationBootstrapResult(
      config: .defaults,
      keymap: keymap,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .defaulted,
      diagnostics: []
    )
  }

  private static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }

    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  private func defaultShellActionContext() -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: nil,
      workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
      activePanelMode: .files
    )
  }
}

private enum RuntimeTraceParseError: Error {
  case missingTraceLine(name: String)
}

private enum StubFailure: Error {
  case generic
}

private final class ActivityDraftCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var drafts: [ActivityEventDraft] = []

  func append(_ draft: ActivityEventDraft) {
    lock.lock()
    defer { lock.unlock() }
    drafts.append(draft)
  }

  func values() -> [ActivityEventDraft] {
    lock.lock()
    defer { lock.unlock() }
    return drafts
  }
}

private final class FakeCommandRoutingMonitor: CommandRoutingMonitoring {
  private(set) var installCallCount = 0
  private let route: (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision
  private let eventFilter: (NSEvent) -> Bool

  init(
    route: @escaping (NSEvent, ShortcutKeyEvent) -> ShortcutRouteDecision,
    eventFilter: @escaping (NSEvent) -> Bool = { _ in true }
  ) {
    self.route = route
    self.eventFilter = eventFilter
  }

  func install() {
    installCallCount += 1
  }

  func route(event: NSEvent, keyEvent: ShortcutKeyEvent) -> ShortcutRouteDecision {
    guard eventFilter(event) else {
      return .appKitPassthrough
    }
    return route(event, keyEvent)
  }
}

private func keyEvent(
  characters: String,
  modifierFlags: NSEvent.ModifierFlags,
  keyCode: UInt16,
  windowNumber: Int = 0
) -> NSEvent {
  NSEvent.keyEvent(
    with: .keyDown,
    location: .zero,
    modifierFlags: modifierFlags,
    timestamp: 0,
    windowNumber: windowNumber,
    context: nil,
    characters: characters,
    charactersIgnoringModifiers: characters,
    isARepeat: false,
    keyCode: keyCode
  )!
}

extension ShortcutRouteContext {
  fileprivate static let workspace = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
