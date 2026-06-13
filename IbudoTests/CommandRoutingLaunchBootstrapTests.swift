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

  func testViewMenuPaneCommandsAreOrdered() {
    let menu = AppShellViewMenuDescriptor.paneOperations

    XCTAssertEqual(
      menu.map(\.actionID.rawValue),
      [
        "pane.focus_left",
        "pane.focus_right",
        "pane.focus_up",
        "pane.focus_down",
        "pane.move_left",
        "pane.move_right",
        "pane.move_up",
        "pane.move_down",
        "pane.split_right",
        "pane.split_down",
        "pane.toggle_maximize",
        "pane.rename",
        "pane.clear_title",
        "pane.close",
        "workspace_tab.previous",
        "workspace_tab.next",
        "workspace_tab.first",
        "workspace_tab.last",
      ]
    )
  }

  func testViewMenuPaneCommandsAreGrouped() {
    XCTAssertEqual(
      AppShellViewMenuDescriptor.sections.map(\.title),
      [
        "Focus Pane",
        "Move Pane",
        "Split Pane",
        "Maximize Pane",
        "Rename Pane",
        "Close Pane",
        "Workspace Tab",
      ]
    )
  }

  func testViewMenuAvailabilityRefreshIncludesPaneAndWorkspaceTabActions() {
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.split_right"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.focus_left"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.next"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.close"))
    XCTAssertFalse(IbudoApp.shouldRefreshViewMenuAvailability(after: "command_palette.open"))
    XCTAssertFalse(
      IbudoApp.shouldRefreshViewMenuAvailability(after: "diagnostics.copy_action_context"))
  }

  func testViewMenuPaneRequestIncludesFocusedPaneTarget() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )
    let request = IbudoApp.viewMenuActionRequest(for: "pane.close", context: context)

    XCTAssertEqual(request.id, "pane.close")
    XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(request.payload["pane_id"], .string("pane-2"))
  }

  func testViewMenuWorkspaceTabRequestHasNoPanePayload() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )

    let request = IbudoApp.viewMenuActionRequest(for: "workspace_tab.next", context: context)

    XCTAssertEqual(request.id, "workspace_tab.next")
    XCTAssertTrue(request.payload.isEmpty)
  }

  func testViewMenuPaneRenameRequestIncludesFocusedPaneTitleAndCanDispatch() throws {
    let registry = try ActionRegistry.builtIns(
      paneActions: PaneActionHandlers(handler: { request, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    )
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      focusedPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )

    let request = IbudoApp.viewMenuActionRequest(for: "pane.rename", context: context)
    let dispatcher = ActionDispatcher(registry: registry)

    XCTAssertEqual(request.payload["title"], .string("server"))
    XCTAssertTrue(dispatcher.canDispatch(request, context: context))
  }

  func testViewMenuShortcutSuffixUsesEffectiveKeymap() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.menuShortcutSuffix(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      ),
      "⌃⌥←"
    )
  }

  func testDisplayLabelOrdersCommandAndOptionModifiers() {
    XCTAssertEqual(IbudoApp.displayLabel(for: Shortcut("cmd-option-left")), "⌥⌘←")
  }

  func testDisplayLabelUsesStableKnownModifierOrder() {
    XCTAssertEqual(IbudoApp.displayLabel(for: Shortcut("cmd-shift-left")), "⇧⌘←")
    XCTAssertEqual(IbudoApp.displayLabel(for: Shortcut("cmd-p")), "⌘P")
  }

  func testMenuTitleForCommandPaletteStaysCleanWithDefaultShortcut() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.menuTitle(
        "Command Palette",
        for: "command_palette.open",
        shortcutMap: runtime.shortcutMap
      ),
      "Command Palette"
    )
  }

  func testNativeMenuShortcutDescriptorForCommandPUsesCommandModifier() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "command_palette.open",
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("p"), modifiers: .command)
    )
  }

  func testNativeMenuShortcutDescriptorReflectsRemappedShortcut() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-shift-left"),
            value: .action("pane.move_left", payload: [:])
          )
        ])
      )
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .leftArrow, modifiers: [.command, .shift])
    )
  }

  func testNativeMenuShortcutDescriptorForControlOptionLeftUsesArrowKey() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .leftArrow, modifiers: [.control, .option])
    )
  }

  func testDisabledShortcutProducesNoNativeMenuShortcutDescriptor() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("ctrl-option-left"),
            value: .disabled
          )
        ])
      )
    )

    XCTAssertNil(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      )
    )
  }

  func testViewMenuCommandUsesNativeDescriptorDataFromEffectiveKeymap() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )
    let splitRight = try XCTUnwrap(
      AppShellViewMenuDescriptor.paneOperations.first {
        $0.actionID.rawValue == "pane.split_right"
      })

    XCTAssertEqual(splitRight.title, "Split Right")
    XCTAssertEqual(
      IbudoApp.menuTitle(
        splitRight.title, for: "pane.split_right", shortcutMap: runtime.shortcutMap),
      "Split Right"
    )
    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "pane.split_right",
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("d"), modifiers: .command)
    )
  }

  func testViewMenuShortcutSuffixReflectsRemappedKeymap() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-shift-left"),
            value: .action("pane.move_left", payload: [:])
          )
        ])
      )
    )

    XCTAssertEqual(
      IbudoApp.menuShortcutSuffix(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      ),
      "⇧⌘←"
    )
  }

  func testRemappedPaneShortcutDispatchesThroughShortcutRouter() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-shift-left"),
            value: .action("pane.move_left", payload: [:])
          )
        ])
      )
    )

    XCTAssertEqual(
      runtime.router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-left"), isTextInput: false),
        context: ShortcutRouteContext(
          activeContexts: [.terminalPane],
          actionContext: ActionContextSnapshot()
        )
      ),
      .dispatch(ActionRequest(id: "pane.move_left"), ActionContextSnapshot())
    )
  }

  func testOldPaneShortcutPassesThroughAfterRemap() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-shift-left"),
            value: .action("pane.move_left", payload: [:])
          )
        ])
      )
    )

    XCTAssertEqual(
      runtime.router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-option-left"), isTextInput: false),
        context: ShortcutRouteContext(
          activeContexts: [.terminalPane],
          actionContext: ActionContextSnapshot()
        )
      ),
      .appKitPassthrough
    )
  }

  func testViewMenuShortcutSuffixIsNilWhenActionUnbound() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("ctrl-option-left"),
            value: .disabled
          )
        ])
      )
    )

    XCTAssertNil(
      IbudoApp.menuShortcutSuffix(
        for: "pane.move_left",
        shortcutMap: runtime.shortcutMap
      )
    )
  }

  func testCommandPaletteShortcutSuffixUsesEffectiveKeymap() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.menuShortcutSuffix(
        for: "command_palette.open",
        shortcutMap: runtime.shortcutMap
      ),
      "⌘P"
    )
  }

  func testKeyboardMenuShortcutEventReadsCurrentKeyDownEvent() {
    let event = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      windowNumber: 1,
      timestamp: 12.5
    )

    let shortcutEvent = IbudoApp.keyboardMenuShortcutEvent(from: event)

    XCTAssertNotNil(shortcutEvent)
    XCTAssertIdentical(shortcutEvent?.event, event)
    XCTAssertEqual(shortcutEvent?.keyEvent.shortcut, Shortcut("cmd-p"))
    XCTAssertEqual(
      shortcutEvent?.keyEvent, ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false))
    XCTAssertEqual(shortcutEvent?.event.timestamp, 12.5)
  }

  func testMouseMenuActivationIsNotKeyboardShortcutEvent() {
    let event = NSEvent.mouseEvent(
      with: .leftMouseUp,
      location: .zero,
      modifierFlags: [.command],
      timestamp: 12.7,
      windowNumber: 1,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: 0
    )

    XCTAssertNotNil(event)
    XCTAssertNil(IbudoApp.keyboardMenuShortcutEvent(from: event))
  }

  func testKeyboardMenuShortcutOnlySuppressesMenuActionForDispatchDecision() {
    XCTAssertTrue(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(
        for: .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
      )
    )
    XCTAssertFalse(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(for: .handled(.commandPalette))
    )
    XCTAssertFalse(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(for: .nativeInputPassthrough)
    )
    XCTAssertFalse(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(for: .terminalPassthrough)
    )
    XCTAssertFalse(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(for: .appKitPassthrough)
    )
  }

  func testMovePaneCommandsHaveDefaultShortcuts() {
    let defaults = Dictionary(
      uniqueKeysWithValues: IbudoKeymap.defaults.bindings.compactMap { binding in
        binding.value.actionID.map { ($0, binding.shortcut) }
      })

    XCTAssertEqual(defaults["pane.move_left"], Shortcut("ctrl-option-left"))
    XCTAssertEqual(defaults["pane.move_right"], Shortcut("ctrl-option-right"))
    XCTAssertEqual(defaults["pane.move_up"], Shortcut("ctrl-option-up"))
    XCTAssertEqual(defaults["pane.move_down"], Shortcut("ctrl-option-down"))
  }

  func testViewMenuPaneCommandsDoNotOwnShortcutDefinitions() {
    XCTAssertEqual(
      AppShellViewMenuDescriptor.paneOperations.map(\.actionID.rawValue).contains("pane.move_left"),
      true
    )
  }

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

  func testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 10.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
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
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    let monitor = try XCTUnwrap(createdMonitor)
    _ = monitor.route(event: event, keyEvent: keyEvent)
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )

    XCTAssertEqual(counter.count, 1)
  }

  func testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 11.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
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
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )
    let monitor = try XCTUnwrap(createdMonitor)
    _ = monitor.route(event: event, keyEvent: keyEvent)

    XCTAssertEqual(counter.count, 1)
  }

  func testShortcutDispatchInvokesPostDispatchObserver() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "pane.split_right",
      shortcut: Shortcut("cmd-d"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "d",
      modifierFlags: [.command],
      keyCode: 2,
      timestamp: 30.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-d"), isTextInput: false)
    var observedRequest: ActionRequest?
    var observedResult: ActionDispatchResult?

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { request, result in
        observedRequest = request
        observedResult = result
      }
    )

    XCTAssertEqual(counter.count, 1)
    XCTAssertEqual(observedRequest?.id, "pane.split_right")
    XCTAssertEqual(observedResult, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
  }

  func testDeduplicatedShortcutDoesNotInvokePostDispatchObserverAgain() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "pane.split_right",
      shortcut: Shortcut("cmd-d"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "d",
      modifierFlags: [.command],
      keyCode: 2,
      timestamp: 31.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-d"), isTextInput: false)
    var observedCount = 0

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { _, _ in observedCount += 1 }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { _, _ in observedCount += 1 }
    )

    XCTAssertEqual(counter.count, 1)
    XCTAssertEqual(observedCount, 1)
  }

  func testMenuKeyboardFallbackSuppressesAlreadyHandledShortcutAcrossWindowMismatch() throws {
    let openCount = DispatchCounter()
    let contextRecorder = SnapshotRecorder()
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace,
              shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:])
            )
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { context in
          openCount.increment()
          contextRecorder.value = context
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let fallbackEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 456
    )
    let shortcutContext = AppShellRouteContextProvider.routeContext(for: shortcutEvent)

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: shortcutContext
    )

    var didDispatch = false
    if case .dispatch = decision {
      didDispatch = true
    }
    XCTAssertTrue(didDispatch)
    XCTAssertEqual(openCount.count, 1)
    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(fallbackEvent)
    )
    XCTAssertEqual(openCount.count, 1)
  }

  func testMenuKeyboardFallbackDoesNotSuppressDifferentTimestamp() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let unrelatedEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 789
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent)
    )

    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(unrelatedEvent)
    )
  }

  func testDistinctKeyboardEventsStillDispatchSeparately() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let firstEvent = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 12.0
    )
    let secondEvent = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 12.1
    )
    let firstContext = AppShellRouteContextProvider.routeContext(for: firstEvent)
    let secondContext = AppShellRouteContextProvider.routeContext(for: secondEvent)

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: firstEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      runtime: runtime,
      routeContext: firstContext,
      runtimeTraceRecorder: nil,
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: secondEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      runtime: runtime,
      routeContext: secondContext,
      runtimeTraceRecorder: nil,
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    XCTAssertEqual(counter.count, 2)
  }

  func testNativeKeyEquivalentUsesEventWindowContext() throws {
    let previousActionContext = AppShellRouteContextProvider.currentActionContext
    defer { AppShellRouteContextProvider.currentActionContext = previousActionContext }
    let contextRecorder = SnapshotRecorder()
    AppShellRouteContextProvider.currentActionContext = {
      return ActionContextSnapshot(focusedWindowID: "4241")
    }

    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { context in
          contextRecorder.value = context
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let event = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let handled = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
      event: event,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )

    XCTAssertTrue(handled)
    XCTAssertEqual(contextRecorder.value?.focusedWindowID, "4241")
  }

  func testSuppressedKeyboardMenuFallbackRecordsNoSecondDispatch() throws {
    let dispatchCount = DispatchCounter()
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          dispatchCount.increment()
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let menuFallbackEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 456
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent)
    )

    if !CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(menuFallbackEvent) {
      _ = RuntimeLaunchBootstrap.dispatchWithTrace(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(),
        runtime: runtime,
        source: "menu"
      )
    }

    XCTAssertEqual(dispatchCount.count, 1)
  }

  func testKeyboardMenuFallbackSuppressorPrunesOldHandledShortcuts() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let suppressorLimit = 32
    let keyCode: UInt16 = 40
    for index in 0..<suppressorLimit + 1 {
      let event = keyEvent(
        characters: "k",
        modifierFlags: [.command],
        keyCode: keyCode,
        timestamp: TimeInterval(index)
      )
      _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: event,
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        runtime: runtime,
        routeContext: AppShellRouteContextProvider.routeContext(for: event)
      )
    }

    let oldestHandledEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: keyCode,
      windowNumber: 4251,
      timestamp: 0
    )
    let newestHandledEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: keyCode,
      windowNumber: 4251,
      timestamp: TimeInterval(suppressorLimit)
    )

    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(oldestHandledEvent)
    )
    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(newestHandledEvent)
    )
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
    let previousWindowActionContext = AppShellRouteContextProvider.actionContextForWindow
    AppShellRouteContextProvider.currentActionContext = {
      self.defaultShellActionContext()
    }
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }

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
      AppShellRouteContextProvider.actionContextForWindow = previousWindowActionContext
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

private final class SnapshotRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var captured: ActionContextSnapshot?

  var value: ActionContextSnapshot? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return captured
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      captured = newValue
    }
  }
}

private final class DispatchCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func increment() {
    lock.lock()
    defer { lock.unlock() }
    value += 1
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

private func actionDescriptor(
  id: ActionID,
  counter: DispatchCounter,
  context: KeymapContext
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
    handler: { request, _ in
      counter.increment()
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  )
}

@MainActor
private func runtimeWithCountingAction(
  actionID: ActionID,
  shortcut: Shortcut,
  context: KeymapContext,
  counter: DispatchCounter
) throws -> CommandRoutingRuntime {
  let keymap = IbudoKeymap(
    bindings: [
      KeymapBinding(
        context: context,
        shortcut: shortcut,
        value: .action(actionID, payload: [:])
      )
    ]
  )
  let registry = try ActionRegistry(descriptors: [
    actionDescriptor(id: actionID, counter: counter, context: context)
  ])
  let configuration = bootstrapResult(keymap: keymap)
  return CommandRoutingLaunchBootstrap.runtime(configuration: configuration, registry: registry)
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
