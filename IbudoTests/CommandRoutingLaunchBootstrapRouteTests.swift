import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandRoutingLaunchBootstrapRouteTests: XCTestCase {
  override func setUp() {
    super.setUp()
    MainActor.assumeIsolated {
      AppShellRouteContextProvider.currentActionContext = {
        Self.defaultRouteActionContext
      }
      AppShellRouteContextProvider.isCommandPaletteOpen = { false }
      AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    }
  }

  override func tearDown() {
    MainActor.assumeIsolated {
      AppShellRouteContextProvider.currentActionContext = {
        Self.defaultRouteActionContext
      }
      AppShellRouteContextProvider.isCommandPaletteOpen = { false }
      AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    }
    super.tearDown()
  }

  private static let defaultRouteActionContext = ActionContextSnapshot(
    workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
    activePanelMode: .files
  )

  func testInstallNoOpsForNilRuntime() {
    let store = CommandRoutingMonitorStore()
    var factoryCallCount = 0

    CommandRoutingLaunchBootstrap.install(
      runtime: nil,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        factoryCallCount += 1
        return FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
      }
    )

    XCTAssertNil(store.monitor)
    XCTAssertEqual(factoryCallCount, 0)
  }

  func testInstallDoesNotCreateDuplicateMonitor() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let store = CommandRoutingMonitorStore()
    var factoryCallCount = 0
    var createdMonitor: FakeCommandRoutingMonitor?
    let makeMonitor: CommandRoutingMonitorFactory = { route, eventFilter in
      factoryCallCount += 1
      let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
      createdMonitor = monitor
      return monitor
    }

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: makeMonitor
    )
    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: makeMonitor
    )

    XCTAssertEqual(factoryCallCount, 1)
    XCTAssertEqual(createdMonitor?.installCallCount, 1)
    XCTAssertNotNil(store.monitor)
  }

  func testInstalledRouteConsumesUnavailableDispatchResult() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let recorder = InMemoryLifecycleRecorder()
    let collector = ActivityDraftCollector()
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: recorder,
      recordActivity: { draft in
        collector.append(draft)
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
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable action_id=command_palette.open "
            + "diagnostic_code=missing_command_palette_ui"
        )
      ]
    )
    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.unavailable")
    XCTAssertEqual(recordedDrafts[0].actionID, "command_palette.open")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "missing_command_palette_ui")
  }

  func testInstalledRouteConsumesUnavailableTerminalAction() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let recorder = InMemoryLifecycleRecorder()
    let collector = ActivityDraftCollector()
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      routeContext: { _ in
        ShortcutRouteContext(
          activeContexts: [.terminalPane, .workspaceTab, .workspace],
          terminalFocused: true,
          actionContext: ActionContextSnapshot(
            focusedPane: PaneActionContext(
              id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
          )
        )
      },
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: recorder,
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false)
      ),
      .dispatch(
        ActionRequest(id: "terminal.clear"),
        ActionContextSnapshot(
          focusedPane: PaneActionContext(
            id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
        )
      )
    )
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable action_id=terminal.clear "
            + "diagnostic_code=missing_terminal_runtime"
        )
      ]
    )
    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.unavailable")
    XCTAssertEqual(recordedDrafts[0].actionID, "terminal.clear")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "missing_terminal_runtime")
  }

  func testInstalledRouteDoesNotConsumePaneOrGitShortcutsWithoutFocusedRuntimeState() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      }
    )

    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false)
      ),
      .appKitPassthrough
    )
    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(characters: "\r", modifierFlags: [.command], keyCode: 36),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-return"), isTextInput: false)
      ),
      .appKitPassthrough
    )
  }

  func testInstalledRouteIgnoresEventsOutsideMainWindow() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let recorder = InMemoryLifecycleRecorder()
    let store = CommandRoutingMonitorStore()
    let mainWindowNumber = 1001
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      windowNumberProvider: { mainWindowNumber },
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: recorder
    )

    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(
          characters: "p",
          modifierFlags: [.command],
          keyCode: 35,
          windowNumber: mainWindowNumber + 1
        ),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
      ),
      .appKitPassthrough
    )
    XCTAssertEqual(recorder.events, [])
  }

  func testInstalledRouteAcceptsReplacementMainWindowEvents() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))
    let recorder = InMemoryLifecycleRecorder()
    let store = CommandRoutingMonitorStore()
    var currentMainWindowNumber = 1001
    let replacementWindowNumber = 2002
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      windowNumberProvider: { currentMainWindowNumber },
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: recorder
    )
    currentMainWindowNumber = replacementWindowNumber

    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(
          characters: "p",
          modifierFlags: [.command],
          keyCode: 35,
          windowNumber: replacementWindowNumber
        ),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
      ),
      .dispatch(
        ActionRequest(id: "command_palette.open"),
        defaultShellActionContext()
      )
    )
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable action_id=command_palette.open "
            + "diagnostic_code=missing_command_palette_ui"
        )
      ]
    )
  }

  func testInstalledRouteCanUseInjectedFocusedPaneAndGitContexts() throws {
    let runtime = try runtimeWithAvailableActions([
      actionDescriptor(id: "terminal.clear", context: .terminalPane),
      actionDescriptor(id: "git.commit", context: .gitPanel),
    ])
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      routeContext: { _ in
        ShortcutRouteContext(
          activeContexts: [.terminalPane, .gitPanel, .workspaceTab, .workspace],
          actionContext: ActionContextSnapshot()
        )
      },
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      }
    )

    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false)
      ),
      .dispatch(ActionRequest(id: "terminal.clear"), ActionContextSnapshot())
    )
    XCTAssertEqual(
      createdMonitor?.route(
        event: keyEvent(characters: "\r", modifierFlags: [.command], keyCode: 36),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-return"), isTextInput: false)
      ),
      .dispatch(ActionRequest(id: "git.commit"), ActionContextSnapshot())
    )
  }

  func testTerminalKeyEquivalentQueryDefersCommandQuitToHost() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )
    let event = keyEvent(characters: "q", modifierFlags: [.command], keyCode: 12)

    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
        event: event,
        runtime: runtime,
        routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
      )
    )
  }

  func testTerminalKeyEquivalentQueryDefersCommandQuitToHostWithoutRuntime() {
    let event = keyEvent(characters: "q", modifierFlags: [.command], keyCode: 12)

    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(event: event)
    )
  }

  func testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )
    let event = keyEvent(characters: ",", modifierFlags: [.command], keyCode: 43)

    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
        event: event,
        runtime: runtime,
        routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
      )
    )
  }

  func testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )
    let event = keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43)

    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
        event: event,
        runtime: runtime,
        routeContext: .terminalFocusedForHostShortcutPolicyRouteTests
      )
    )
  }

  func testInstalledRouteContextUsesWorkspaceTabRuntime() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let previousActionContext = AppShellRouteContextProvider.currentActionContext
    let previousWindowActionContext = AppShellRouteContextProvider.actionContextForWindow
    AppShellRouteContextProvider.currentActionContext = {
      store.actionContext(focusedWindowID: "window-1")
    }
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    defer {
      AppShellRouteContextProvider.currentActionContext = previousActionContext
      AppShellRouteContextProvider.actionContextForWindow = previousWindowActionContext
    }

    let context = AppShellRouteContextProvider.currentActionContext()

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-2")
    XCTAssertEqual(context.workspaceTab?.index, 2)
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

  private func runtimeWithAvailableActions(
    _ descriptors: [ActionDescriptor],
    keymap: IbudoKeymap = .defaults
  ) throws -> CommandRoutingRuntime {
    let registry = try ActionRegistry(descriptors: descriptors)
    let buildResult = EffectiveShortcutMap.build(keymap: keymap, registry: registry)

    return CommandRoutingRuntime(
      registry: registry,
      shortcutMap: buildResult.map,
      router: ShortcutRouter(map: buildResult.map),
      dispatcher: ActionDispatcher(registry: registry),
      keyboardDispatchDeduplicator: ShortcutKeyboardDispatchDeduplicator(),
      diagnostics: buildResult.diagnostics,
      conflictDiagnostics: buildResult.conflictDiagnostics
    )
  }

  private func defaultShellActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
      activePanelMode: .files
    )
  }

  private func actionDescriptor(
    id: ActionID,
    context: ActionContext
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .system,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }

  private func keyEvent(
    characters: String,
    modifierFlags: NSEvent.ModifierFlags,
    keyCode: UInt16,
    windowNumber: Int = 0,
    timestamp: TimeInterval = 0
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifierFlags,
      timestamp: timestamp,
      windowNumber: windowNumber,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: keyCode
    )!
  }
}

extension ShortcutRouteContext {
  fileprivate static let terminalFocusedForHostShortcutPolicyRouteTests = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )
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

@MainActor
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
