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

extension ShortcutRouteContext {
  fileprivate static let workspace = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )
}
