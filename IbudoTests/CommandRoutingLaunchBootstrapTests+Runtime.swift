import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension CommandRoutingLaunchBootstrapTests {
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
        context: ShortcutRouteContext(
          activeContexts: [.workspace],
          actionContext: ActionContextSnapshot()
        )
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

  func testRuntimeRecordsInvalidLeaderPayloadDiagnosticAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let sequence = LeaderSequence(keys: ["1"])
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace,
          sequence: sequence,
          value: .action("workspace_tab.goto", payload: ["index": .string("one")])
        ))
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
          "command_routing.leader.invalid action_id=workspace_tab.goto "
            + "context=Workspace leader_sequence=1 diagnostic_code=invalid_leader_payload"
        )
      ]
    )
  }

  func testRuntimeRecordsInvalidLeaderActionDiagnosticAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace,
          sequence: LeaderSequence(keys: ["x"]),
          value: .action("missing.leader_action", payload: [:])
        ))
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
          "command_routing.leader.invalid action_id=missing.leader_action "
            + "context=Workspace leader_sequence=x diagnostic_code=invalid_leader_action_id"
        )
      ]
    )
  }

  func testRuntimeRecordsIneligibleLeaderActionDiagnosticAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace,
          sequence: LeaderSequence(keys: ["r"]),
          value: .action("diagnostics.reset_session_restore", payload: [:])
        ))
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
          "command_routing.leader.invalid action_id=diagnostics.reset_session_restore "
            + "context=Workspace leader_sequence=r "
            + "diagnostic_code=ineligible_leader_action_id"
        )
      ]
    )
  }

  func testRuntimeRecordsDeprecatedLeaderAliasDiagnosticAtLaunch() throws {
    let recorder = InMemoryLifecycleRecorder()
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace,
          sequence: LeaderSequence(keys: ["v"]),
          value: .action("pane.split_vertical", payload: [:])
        ))
    ])
    let registry = try ActionRegistry(
      descriptors: [
        actionDescriptor(id: "pane.split_right", counter: DispatchCounter(), context: .workspace)
      ],
      deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
    )

    let runtime = CommandRoutingLaunchBootstrap.runtime(
      load: {
        CommandRoutingLaunchBootstrap.runtime(
          configuration: bootstrapResult(keymap: keymap),
          registry: registry
        )
      },
      recorder: recorder
    )

    XCTAssertNotNil(runtime)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.leader.invalid action_id=pane.split_right "
            + "context=Workspace leader_sequence=v "
            + "diagnostic_code=deprecated_leader_alias alias=pane.split_vertical"
        )
      ]
    )
  }

  func testRuntimeRecordsLeaderConflictDiagnosticAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let sequence = LeaderSequence(keys: ["x"])
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace,
          sequence: sequence,
          value: .action("workspace_tab.next", payload: [:])
        )),
      .leader(
        LeaderKeymapBinding(
          context: .terminalPane,
          sequence: sequence,
          value: .action("terminal.clear", payload: [:])
        )),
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
          "command_routing.leader.conflict leader_sequence=x "
            + "left_context=Workspace right_context=TerminalPane "
            + "left_action_id=workspace_tab.next right_action_id=terminal.clear "
            + "diagnostic_code=exact_leader_conflict"
        )
      ]
    )
  }

  func testRuntimeRecordsConfiguredLeaderShortcutConflictDiagnosticAtLaunch() {
    let recorder = InMemoryLifecycleRecorder()
    let leaderShortcut = Shortcut("space")
    let sequence = LeaderSequence(keys: ["w"])
    var config = IbudoConfig.defaults
    config.keymap.leader = leaderShortcut
    let keymap = IbudoKeymap(bindingEntries: [
      .regular(
        KeymapBinding(
          context: .workspace,
          shortcut: leaderShortcut,
          value: .action("command_palette.open", payload: [:])
        )),
      .leader(
        LeaderKeymapBinding(
          context: .terminalPane,
          sequence: sequence,
          value: .action("terminal.clear", payload: [:])
        )),
    ])

    let runtime = CommandRoutingLaunchBootstrap.runtime(
      load: {
        try CommandRoutingLaunchBootstrap.runtime(
          configuration: bootstrapResult(config: config, keymap: keymap))
      },
      recorder: recorder
    )

    XCTAssertNotNil(runtime)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.shortcut.conflict shortcut=space "
            + "regular_context=Workspace leader_context=TerminalPane "
            + "regular_action_id=command_palette.open leader_action_id=terminal.clear "
            + "leader_sequence=w diagnostic_code=configured_leader_shortcut_conflict"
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
}
