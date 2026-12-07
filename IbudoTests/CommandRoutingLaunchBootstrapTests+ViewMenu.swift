import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

extension CommandRoutingLaunchBootstrapTests {
  func testViewMenuContainsFixedBrowserSectionInRequiredOrder() throws {
    let section = try XCTUnwrap(
      AppShellViewMenuDescriptor.sections.first { $0.title == "Browser" })

    XCTAssertEqual(
      section.items.map(\.title),
      [
        "Back", "Forward", "Reload", "Copy URL", "Focus Address Bar", "Focus WebView",
        "Open Externally",
      ])
    XCTAssertEqual(
      section.items.map(\.actionID.rawValue),
      [
        "browser.back", "browser.forward", "browser.reload", "browser.copy_url",
        "browser.focus_address_bar", "browser.focus_webview", "browser.open_externally",
      ])
  }

  func testBrowserViewMenuRequestUsesOnlyCapturedKeyboardOwner() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
      keyboardOwnerPane: PaneActionContext(
        id: "keyboard", index: 2, kind: .browser, title: "Keyboard"),
      selectedPane: PaneActionContext(id: "selected", index: 0, kind: .browser, title: "Selected"),
      deliveryTargetPane: PaneActionContext(
        id: "delivery", index: 1, kind: .browser, title: "Delivery")
    )

    XCTAssertEqual(
      IbudoApp.viewMenuActionRequest(for: "browser.back", context: context),
      ActionRequest(
        id: "browser.back",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("keyboard"),
        ]))
  }

  func testBrowserViewMenuUsesEffectiveDefaultShortcutLabels() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults))

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "browser.back", shortcutMap: runtime.shortcutMap),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("["), modifiers: .command))
    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "browser.focus_address_bar", shortcutMap: runtime.shortcutMap),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("l"), modifiers: .command))
    XCTAssertNil(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "browser.copy_url", shortcutMap: runtime.shortcutMap))
  }

  func testBrowserViewMenuAvailabilityUsesKeyboardOwnerAndLiveCapability() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in })
    let tabID = runtime.workspaceTabStore.selectedTabID
    guard
      case .created = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://first.example")), in: tabID)
    else { return XCTFail("Failed to seed browser pane") }
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .browser })
    let item = try XCTUnwrap(
      AppShellViewMenuDescriptor.paneOperations.first { $0.actionID == "browser.copy_url" })
    let browserContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Main"),
      keyboardOwnerPane: PaneActionContext(
        id: pane.id, index: pane.displayIndex, kind: .browser, title: pane.effectiveTitle),
      selectedPane: PaneActionContext(id: "selected", index: 1, kind: .terminal, title: "Shell"))

    XCTAssertTrue(
      IbudoApp.isViewMenuActionAvailable(
        item, runtime: runtime.commandRoutingRuntime, context: browserContext))
    var outsideContext = browserContext
    outsideContext.keyboardOwnerPane = PaneActionContext(
      id: "terminal", index: 0, kind: .terminal, title: "Shell")
    XCTAssertFalse(
      IbudoApp.isViewMenuActionAvailable(
        item, runtime: runtime.commandRoutingRuntime, context: outsideContext))

    var unavailablePane = pane
    unavailablePane.browserContext = BrowserPaneContext()
    _ = runtime.workspaceTabStore.replacePaneContent(pane.id, with: unavailablePane, in: tabID)
    XCTAssertFalse(
      IbudoApp.isViewMenuActionAvailable(
        item, runtime: runtime.commandRoutingRuntime, context: browserContext))
  }

  func testBrowserViewMenuIgnoresSelectedBrowserPaneWithoutKeyboardOwner() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in })
    let tabID = runtime.workspaceTabStore.selectedTabID
    guard
      case .created = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://first.example")), in: tabID)
    else { return XCTFail("Failed to seed browser pane") }
    var context = runtime.currentActionContext()
    context.keyboardOwnerPane = nil
    XCTAssertEqual(context.selectedOrCurrentPane?.kind, PaneKind.browser)

    // Copy URL needs no live web view, so only the keyboard-owner gate can make it unavailable.
    let item = try XCTUnwrap(
      AppShellViewMenuDescriptor.paneOperations.first { $0.actionID == "browser.copy_url" })
    var focused = context
    focused.keyboardOwnerPane = context.selectedOrCurrentPane
    XCTAssertTrue(
      IbudoApp.isViewMenuActionAvailable(item, runtime: runtime.commandRoutingRuntime, context: focused))
    XCTAssertFalse(
      IbudoApp.isViewMenuActionAvailable(item, runtime: runtime.commandRoutingRuntime, context: context))
    XCTAssertEqual(
      IbudoApp.dispatchViewMenuAction(item, context: context, runtime: runtime.commandRoutingRuntime),
      ActionDispatchResult.unavailable(
        ActionUnavailable(
          reason: "Focus a browser pane first.", diagnosticCode: "browser_target_missing")))
  }

  func testViewMenuAvailabilitySnapshotResolvesActionContextOnce() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )
    var contextRequestCount = 0

    let availability = IbudoApp.viewMenuAvailabilitySnapshot(
      items: AppShellViewMenuDescriptor.paneOperations,
      runtime: runtime,
      currentActionContext: {
        contextRequestCount += 1
        return ActionContextSnapshot()
      }
    )

    XCTAssertEqual(contextRequestCount, 1)
    XCTAssertEqual(availability.count, AppShellViewMenuDescriptor.paneOperations.count)
  }

  func testBrowserViewMenuDispatchUsesTracedMenuRouteAndExactKeyboardOwner() throws {
    let copied = BrowserMenuCopiedURLs()
    let lines = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: lines.enqueue)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: traceRecorder,
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { value in
        copied.append(value)
        return true
      })
    let tabID = runtime.workspaceTabStore.selectedTabID
    guard
      case .created = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://first.example")), in: tabID)
    else { return XCTFail("Failed to seed first browser pane") }
    let first = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .browser })
    guard
      case .created = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://second.example")), in: tabID)
    else { return XCTFail("Failed to seed second browser pane") }
    let second = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .browser && $0.id != first.id
      })
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Main"),
      keyboardOwnerPane: PaneActionContext(
        id: first.id, index: first.displayIndex, kind: .browser, title: first.effectiveTitle),
      selectedPane: PaneActionContext(
        id: second.id, index: second.displayIndex, kind: .browser, title: second.effectiveTitle),
      deliveryTargetPane: PaneActionContext(
        id: second.id, index: second.displayIndex, kind: .browser, title: second.effectiveTitle))
    let item = try XCTUnwrap(
      AppShellViewMenuDescriptor.paneOperations.first { $0.actionID == "browser.copy_url" })
    var observedRequest: ActionRequest?
    var observedResult: ActionDispatchResult?

    let result = IbudoApp.dispatchViewMenuAction(
      item,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: traceRecorder,
        recorder: InMemoryLifecycleRecorder()),
      postDispatchObserver: { request, result in
        observedRequest = request
        observedResult = result
      })

    let expectedRequest = ActionRequest(
      id: "browser.copy_url",
      payload: [
        "workspace_tab_id": .string(tabID.rawValue),
        "pane_id": .string(first.id.rawValue),
      ])
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.copy_url")))
    XCTAssertEqual(observedRequest, expectedRequest)
    XCTAssertEqual(observedResult, result)
    XCTAssertEqual(copied.values, ["https://first.example"])
    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["action.id"] as? String, "browser.copy_url")
    XCTAssertEqual(attributes["action.source"] as? String, "menu")
    XCTAssertEqual(attributes["action.result"] as? String, "succeeded")
  }

  func testViewMenuPaneCommandsAreOrdered() {
    let menu = AppShellViewMenuDescriptor.paneOperations

    XCTAssertFalse(menu.map(\.actionID).contains("diagnostics.reset_session_restore"))
    XCTAssertEqual(
      menu.map(\.id),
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
        "workspace_tab.rename",
        "pane.clear_title",
        "pane.close",
        "browser.back",
        "browser.forward",
        "browser.reload",
        "browser.copy_url",
        "browser.focus_address_bar",
        "browser.focus_webview",
        "browser.open_externally",
        "workspace_tab.goto.1",
        "workspace_tab.goto.2",
        "workspace_tab.goto.3",
        "workspace_tab.goto.4",
        "workspace_tab.goto.5",
        "workspace_tab.goto.6",
        "workspace_tab.goto.7",
        "workspace_tab.goto.8",
        "workspace_tab.goto.9",
        "workspace_tab.goto.last",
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
        "Browser",
        "Workspace Tab",
      ]
    )
  }

  func testViewMenuAvailabilityRefreshIncludesPaneWorkspaceAndWorkspaceTabActions() {
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.split_right"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "pane.focus_left"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace.create"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace.next"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace.previous"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.next"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "workspace_tab.close"))
    XCTAssertTrue(IbudoApp.shouldRefreshViewMenuAvailability(after: "terminal.new_pane"))
    XCTAssertFalse(IbudoApp.shouldRefreshViewMenuAvailability(after: "command_palette.open"))
    XCTAssertFalse(
      IbudoApp.shouldRefreshViewMenuAvailability(after: "diagnostics.copy_action_context"))
  }

  func testKeyboardMenuShortcutSuppressesConsumedLeaderDecision() {
    XCTAssertTrue(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(for: .handled(.leader))
    )
  }

  func testPostDispatchObserverRefreshesViewMenuAvailabilityAfterWorkspaceAction() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      selectedWorkspaceContext: {
        runtime.workspaceStore.selectedWorkspaceActionContext()
      }
    )
    let observer = makeWorkspaceTabDispatchObserver(
      projectionProvider: { projection }
    )
    // The server's batch adds the workspace; selecting it is the action under test.
    runtime.workspaceStore.createWorkspace(name: "Feature")
    runtime.workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    let initialRevision = projection.viewMenuAvailabilityRevision
    let request = ActionRequest(
      id: "workspace.select", payload: ["workspace_id": .string("workspace-1")])
    let result = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    observer(request, result)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    XCTAssertEqual(projection.actionContext().workspace?.id, "workspace-1")
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testViewMenuPaneRequestIncludesSelectedPaneTarget() {
    let pane = PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      selectedPane: pane,
      deliveryTargetPane: pane
    )
    let request = IbudoApp.viewMenuActionRequest(for: "pane.close", context: context)

    XCTAssertEqual(request.id, "pane.close")
    XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(request.payload["pane_id"], .string("pane-2"))
  }

  func testViewMenuWorkspaceTabRequestsHaveNoPayload() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      keyboardOwnerPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )

    let actionIDs: [ActionID] = ["workspace_tab.next", "workspace_tab.create"]
    for actionID in actionIDs {
      let request = IbudoApp.viewMenuActionRequest(for: actionID, context: context)

      XCTAssertEqual(request.id, actionID, actionID.rawValue)
      XCTAssertTrue(request.payload.isEmpty, actionID.rawValue)
    }
  }

  func testViewMenuWorkspaceTabGotoItemsCarryPayloads() throws {
    let section = try XCTUnwrap(
      AppShellViewMenuDescriptor.sections.first { $0.title == "Workspace Tab" }
    )

    XCTAssertEqual(section.items.count, 10)
    XCTAssertEqual(
      section.items[0].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
    )
    XCTAssertEqual(
      section.items[8].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(9)])
    )
    XCTAssertEqual(
      section.items[9].request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)])
    )
  }

  func testNativeMenuShortcutDescriptorForNewTabUsesCommandT() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "workspace_tab.create",
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("t"), modifiers: .command)
    )
  }

  func testNativeMenuShortcutDescriptorUsesActionRequestPayload() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(3)]),
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("3"), modifiers: .command)
    )
    XCTAssertEqual(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
        shortcutMap: runtime.shortcutMap
      ),
      IbudoApp.NativeMenuShortcutDescriptor(key: .character("0"), modifiers: .command)
    )
  }

  func testViewMenuPaneRenameRequestIncludesSelectedPaneTitleAndCanDispatch() throws {
    let registry = try ActionRegistry.builtIns(
      paneActions: PaneActionHandlers(handler: { request, _, _ in
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    )
    let pane = PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      selectedPane: pane,
      deliveryTargetPane: pane
    )

    let request = IbudoApp.viewMenuActionRequest(for: "pane.rename", context: context)
    let dispatcher = ActionDispatcher(registry: registry)

    XCTAssertEqual(request.payload["title"], .string("server"))
    XCTAssertTrue(dispatcher.canDispatch(request, context: context))
  }

  func testMenuDispatchConfirmsAndRetriesConfirmationPrompt() throws {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
    let confirmations = ConfirmationRecorder()
    let runtime = try confirmationRetryRuntime(
      actionID: "pane.close",
      shortcut: nil,
      context: .workspace,
      prompt: prompt,
      recorder: confirmations
    )
    let request = ActionRequest(id: "pane.close")
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      keyboardOwnerPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )
    var observedResults: [ActionDispatchResult] = []

    let result = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      request,
      context: context,
      runtime: runtime,
      source: "menu",
      confirmAction: { receivedPrompt, receivedRequest, receivedContext in
        XCTAssertEqual(receivedPrompt, prompt)
        XCTAssertEqual(receivedRequest, request)
        XCTAssertEqual(receivedContext, context)
        return true
      },
      postDispatchObserver: { _, result in observedResults.append(result) }
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(confirmations.values(), [.none, .confirmed("close-pane-1")])
    XCTAssertEqual(
      observedResults,
      [
        .requiresConfirmation(prompt),
        .succeeded(ActionDispatchReceipt(actionID: "pane.close")),
      ]
    )
  }

  @MainActor
  func testViewMenuWorkspaceTabGotoMissingPositiveIndexIsUnavailable() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = try ActionRegistry.builtIns(
      paneActions: .storeBacked(
        store: store,
        surfaceForTab: { _ in nil }
      )
    )
    let dispatcher = ActionDispatcher(registry: registry)
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      keyboardOwnerPane: PaneActionContext(id: "pane-1", index: 1, kind: .terminal, title: "server")
    )
    let item = AppShellViewMenuDescriptor.Item(
      id: "workspace_tab.goto.2",
      title: "Go to Tab 2",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(2)]
    )

    let request = IbudoApp.viewMenuActionRequest(for: item, context: context)

    XCTAssertEqual(request, item.request)
    XCTAssertFalse(dispatcher.canDispatch(request, context: context))
    XCTAssertEqual(
      dispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is not available.",
          diagnosticCode: "workspace_tab_index_not_found"
        )
      )
    )
  }

  func testViewMenuWorkspaceTabGotoRequestPreservesPayload() {
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 1, title: "Tab 1"),
      keyboardOwnerPane: PaneActionContext(id: "pane-2", index: 2, kind: .terminal, title: "server")
    )
    let item = AppShellViewMenuDescriptor.Item(
      id: "workspace_tab.goto.3",
      title: "Go to Tab 3",
      actionID: "workspace_tab.goto",
      payload: ["index": .number(3)]
    )

    XCTAssertEqual(IbudoApp.viewMenuActionRequest(for: item, context: context), item.request)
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

  func testDisplayLabelUsesStableModifierOrder() {
    let cases = [
      (Shortcut("cmd-option-left"), "⌥⌘←"),
      (Shortcut("cmd-shift-left"), "⇧⌘←"),
      (Shortcut("cmd-p"), "⌘P"),
    ]

    for (shortcut, expectedLabel) in cases {
      XCTAssertEqual(IbudoApp.displayLabel(for: shortcut), expectedLabel, "Expected \(expectedLabel)")
    }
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

  func testNewTabMenuTitleIncludesLeaderOnlyShortcutSuffix() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .workspace,
              sequence: LeaderSequence(keys: ["w", "n"]),
              value: .action("workspace_tab.create", payload: [:])
            ))
        ])
      )
    )

    XCTAssertEqual(
      IbudoApp.newTabMenuTitle(shortcutMap: runtime.shortcutMap),
      "New Tab\t<leader> w n"
    )
  }

  func testNewTabMenuTitleStaysCleanWithDefaultNativeShortcut() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults)
    )

    XCTAssertEqual(
      IbudoApp.newTabMenuTitle(shortcutMap: runtime.shortcutMap),
      "New Tab"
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

  func testDisabledShortcutProducesNoNativeMenuShortcutDescriptorOrSuffix() throws {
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

    XCTAssertNil(
      IbudoApp.menuShortcutSuffix(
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
          terminalFocused: true,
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

  func testMenuShortcutSuffixUsesLeaderOnlySymbolicShortcutLabel() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .terminalPane,
              sequence: LeaderSequence(keys: ["w", "c"]),
              value: .action("pane.close", payload: [:])
            ))
        ])
      )
    )

    XCTAssertEqual(
      IbudoApp.menuShortcutSuffix(
        for: "pane.close",
        shortcutMap: runtime.shortcutMap
      ),
      "<leader> w c"
    )
  }

  func testMenuTitleIncludesLeaderOnlyShortcutSuffix() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .terminalPane,
              sequence: LeaderSequence(keys: ["w", "c"]),
              value: .action("pane.close", payload: [:])
            ))
        ])
      )
    )

    XCTAssertEqual(
      IbudoApp.menuTitle("Close Pane", for: "pane.close", shortcutMap: runtime.shortcutMap),
      "Close Pane\t<leader> w c"
    )
  }

  func testNativeMenuShortcutDescriptorReturnsNilForLeaderOnlyBinding() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .terminalPane,
              sequence: LeaderSequence(keys: ["w", "c"]),
              value: .action("pane.close", payload: [:])
            ))
        ])
      )
    )

    XCTAssertNil(
      IbudoApp.nativeMenuShortcutDescriptor(
        for: "pane.close",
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

  func testKeyboardMenuShortcutSuppressesDispatchedAndConsumedDecisions() {
    XCTAssertTrue(
      IbudoApp.keyboardMenuShortcutSuppressesMenuAction(
        for: .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
      )
    )
    XCTAssertTrue(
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
    let moveActionIDs = Set([
      "pane.move_left",
      "pane.move_right",
      "pane.move_up",
      "pane.move_down",
    ])
    let defaults = Dictionary(
      uniqueKeysWithValues: IbudoKeymap.defaults.bindings.compactMap { binding in
        binding.value.actionID.flatMap { actionID in
          moveActionIDs.contains(actionID.rawValue) ? (actionID, binding.shortcut) : nil
        }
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
}

private final class BrowserMenuCopiedURLs: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func append(_ value: String) {
    lock.lock()
    storage.append(value)
    lock.unlock()
  }
}
