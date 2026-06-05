import AppKit
import Foundation
import IbudoCommands
import IbudoCore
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

extension ShortcutRouteContext {
  fileprivate static let workspace = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )
}
