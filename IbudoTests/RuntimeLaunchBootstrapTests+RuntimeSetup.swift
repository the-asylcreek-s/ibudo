import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testPrimaryCommandsBelongToViewMenu() {
    XCTAssertEqual(IbudoCommandMenuDescriptor.newTabMenu, .view)
    XCTAssertEqual(IbudoCommandMenuDescriptor.commandPaletteMenu, .view)
  }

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

  func testRuntimeRetainsPostDispatchObserver() throws {
    let database = try Self.migratedDatabase()
    var observedRequestID: ActionID?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        observedRequestID = request.id
      }
    )

    let request = ActionRequest(id: "workspace_tab.next")
    runtime.postDispatchObserver?(request, .succeeded(ActionDispatchReceipt(actionID: request.id)))

    XCTAssertEqual(observedRequestID, "workspace_tab.next")
  }

  func testRuntimeAppTerminationStopsLocalControlEndpointAndFlushesSession() async throws {
    let endpoint = StubRuntimeSetupLocalControlEndpoint(socketPath: "/tmp/ibudo-control.sock")
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in endpoint }
    )

    await runtime.applicationWillTerminate().value

    XCTAssertTrue(endpoint.didStop)
  }

  func testRuntimeObservedLayoutAndFocusMutationsAdvanceLocalControlGeneration() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let initialGeneration = runtime.localControlRuntimeIdentity.contextGeneration

    runtime.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
    runtime.recordObservedSessionFocusMutation(reason: "pane.focus")

    XCTAssertEqual(runtime.localControlRuntimeIdentity.contextGeneration, initialGeneration + 2)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertEqual(
      runtime.localControlRuntimeIdentity.focusObservation(for: paneID)?.paneID, paneID)
  }

  func testRuntimeCreatesPaletteControllerAndUsageStore() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    XCTAssertNotNil(runtime.commandPaletteController)
    XCTAssertNotNil(runtime.commandUsageStore)
  }

  func testRuntimeRouteContextReflectsSelectedWorkspaceTab() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-2")
    XCTAssertEqual(context.workspaceTab?.index, 2)
  }

  func testRuntimeWiresTerminalMetadataSignalsIntoWorkspaceTabStore() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    adapter.emitMetadata("pane-1", .workingDirectory(directory.path))

    XCTAssertEqual(
      runtime.workspaceTabStore.terminalMetadataSnapshot(for: "pane-1")?.reportedCWD,
      directory.path
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.metadataSnapshot(for: "pane-1")?.reportedCWD,
      directory.path
    )
  }

  func testRuntimeRoutesPrepareTimeShellIntegrationMetadataIntoStoreRegistryAndActivityEvents()
    throws
  {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    adapter.metadataSignalsDuringPrepare = [.shellIntegrationStatus(.unavailable)]
    let activityEventStore = ActivityEventStore(database: try Self.migratedDatabase())
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    XCTAssertEqual(
      runtime.workspaceTabStore.terminalMetadataSnapshot(for: "pane-1")?.shellIntegrationStatus,
      .unavailable
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.metadataSnapshot(for: "pane-1")?.shellIntegrationStatus,
      .unavailable
    )
    XCTAssertEqual(
      try activityEventStore.recent(limit: 1).first?.draft.eventType,
      "terminal.shell_integration.unavailable"
    )
  }

  func testActionContextReflectsReportedTerminalCWD() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    adapter.emitMetadata("pane-1", .workingDirectory(directory.path))

    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.localCWD, directory.path)
    XCTAssertEqual(context.commandDeliveryTargetPane?.localCWD, directory.path)
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, directory.path)
  }

  func testInputSendKeyDispatchesToFocusedLocalTerminalRuntime() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)
    let paneID = try XCTUnwrap(context.keyboardOwnerPane?.id)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("ctrl-l")]),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "input.send_key")))
    XCTAssertEqual(
      adapter.deliveredKeyRequests,
      [
        TerminalKeyDeliveryRecord(
          paneContentID: paneID,
          key: try XCTUnwrap(InputKeyStroke("ctrl-l")),
          input: TerminalKeyInputEvent(
            keyCode: 37,
            modifiers: [.control],
            text: "l",
            unshiftedCodepoint: 108
          )
        )
      ]
    )
  }

  func testInputSendKeyDispatchesToFocusedSSHTerminalRuntime() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    _ = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal }
    )

    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("up")]),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "input.send_key")))
    XCTAssertEqual(
      adapter.deliveredKeyRequests,
      [
        TerminalKeyDeliveryRecord(
          paneContentID: sshPane.id,
          key: try XCTUnwrap(InputKeyStroke("up")),
          input: TerminalKeyInputEvent(keyCode: 126)
        )
      ]
    )
  }

  func testInputSendKeyReturnsUnavailableWhenTerminalRuntimeCannotEncodeKey() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("!")]),
      context: context
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Input key '!' is unsupported in the focused terminal.",
          diagnosticCode: "terminal_key_unsupported"
        ))
    )
    XCTAssertEqual(adapter.deliveredKeyRequests, [])
  }

  func testInputKeyDeliveryServiceReturnsUnavailableForNonTerminalFocus() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let service = InputKeyDeliveryService(
      terminalRuntimeRegistry: TerminalRuntimeRegistry(adapter: adapter)
    )
    let key = try XCTUnwrap(InputKeyStroke("ctrl-l"))
    let unsupportedContexts = [
      ActionContextSnapshot(
        keyboardOwnerPane: PaneActionContext(
          id: "composer-1",
          index: 0,
          kind: .browser,
          title: "Composer"
        )
      ),
      ActionContextSnapshot(modalState: "composer"),
      ActionContextSnapshot(
        keyboardOwnerPane: PaneActionContext(
          id: "preview-1",
          index: 0,
          kind: .filePreview,
          title: "README.md"
        )
      ),
      ActionContextSnapshot(
        keyboardOwnerPane: PaneActionContext(
          id: "panel-1",
          index: 0,
          kind: .capturedPanel,
          title: "Files"
        )
      ),
      ActionContextSnapshot(configState: "settings"),
      ActionContextSnapshot(modalState: "command_palette"),
      ActionContextSnapshot(activePanelMode: .files),
      ActionContextSnapshot(keymapState: "shortcut_recorder"),
    ]
    let unavailableContexts = [
      ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Main")
      ),
      ActionContextSnapshot(
        lastTerminalLikePane: TerminalLikeActionContext(id: "terminal-1")
      ),
      ActionContextSnapshot(),
    ]

    for context in unsupportedContexts {
      let availability = service.availability(InputSendKeyRequest(key: key), context: context)
      let result = service.sendKey(InputSendKeyRequest(key: key), context: context)

      XCTAssertEqual(
        availability,
        .unavailable(
          ActionUnavailable(
            reason:
              "Input key delivery is unavailable for \(Self.unsupportedInputContextSummary(context)).",
            diagnosticCode: "input_key_unsupported_context"
          )
        )
      )
      XCTAssertEqual(
        result,
        .unavailable(
          ActionUnavailable(
            reason:
              "Input key delivery is unavailable for \(Self.unsupportedInputContextSummary(context)).",
            diagnosticCode: "input_key_unsupported_context"
          )
        )
      )
    }

    for context in unavailableContexts {
      let availability = service.availability(InputSendKeyRequest(key: key), context: context)
      let result = service.sendKey(InputSendKeyRequest(key: key), context: context)

      XCTAssertEqual(
        availability,
        .unavailable(
          ActionUnavailable(
            reason: "No focused context can receive key input.",
            diagnosticCode: "input_key_context_unavailable"
          )
        )
      )
      XCTAssertEqual(
        result,
        .unavailable(
          ActionUnavailable(
            reason: "No focused context can receive key input.",
            diagnosticCode: "input_key_context_unavailable"
          )
        )
      )
    }
    XCTAssertEqual(adapter.deliveredKeyRequests, [])
  }

  func testInputKeyDeliveryServiceBlocksNonTerminalOwnersOverFocusedTerminal() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let service = InputKeyDeliveryService(
      terminalRuntimeRegistry: TerminalRuntimeRegistry(adapter: adapter)
    )
    let key = try XCTUnwrap(InputKeyStroke("ctrl-l"))
    let focusedTerminal = PaneActionContext(
      id: "terminal-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let contexts = [
      ActionContextSnapshot(modalState: "command_palette", keyboardOwnerPane: focusedTerminal),
      ActionContextSnapshot(configState: "settings", keyboardOwnerPane: focusedTerminal),
      ActionContextSnapshot(keymapState: "shortcut_recorder", keyboardOwnerPane: focusedTerminal),
    ]

    for context in contexts {
      let result = service.sendKey(InputSendKeyRequest(key: key), context: context)

      XCTAssertEqual(
        result,
        .unavailable(
          ActionUnavailable(
            reason:
              "Input key delivery is unavailable for \(Self.unsupportedInputContextSummary(context)).",
            diagnosticCode: "input_key_unsupported_context"
          )
        )
      )
    }
    XCTAssertEqual(adapter.deliveredKeyRequests, [])
  }

  func testInputKeyDeliveryServiceAllowsVisiblePanelWhenTerminalRemainsFocused() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let service = InputKeyDeliveryService(terminalRuntimeRegistry: registry)
    let key = try XCTUnwrap(InputKeyStroke("ctrl-l"))
    let paneID: PaneContentID = "terminal-1"
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "workspace-1",
        paneContentID: paneID,
        paneIndex: 0,
        requestedCWD: "/tmp/project"
      ))
    let context = ActionContextSnapshot(
      keyboardOwnerPane: PaneActionContext(
        id: paneID,
        index: 0,
        kind: .terminal,
        title: "Terminal"
      ),
      activePanelMode: .git
    )

    let availability = service.availability(InputSendKeyRequest(key: key), context: context)
    let result = service.sendKey(InputSendKeyRequest(key: key), context: context)

    XCTAssertEqual(availability, .available)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "input.send_key")))
    XCTAssertEqual(
      adapter.deliveredKeyRequests,
      [
        TerminalKeyDeliveryRecord(
          paneContentID: paneID,
          key: key,
          input: TerminalKeyInputEvent(
            keyCode: 37,
            modifiers: [.control],
            text: "l",
            unshiftedCodepoint: 108
          )
        )
      ]
    )
  }

  func testInputSendKeyAvailabilityReturnsUnavailableForUnsupportedTerminalKey() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingRuntimeMetadataTerminalAdapter() }
    )

    var context = runtime.currentActionContext(focusedWindowID: "window-1")
    context.keyboardOwnerPane = try XCTUnwrap(context.commandDeliveryTargetPane)

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "input.send_key", payload: ["key": .string("!")]),
      context: context
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Input key '!' is unsupported in the focused terminal.",
          diagnosticCode: "terminal_key_unsupported"
        ))
    )
  }

  private static func unsupportedInputContextSummary(_ context: ActionContextSnapshot) -> String {
    if let modalState = context.modalState {
      return "modal:\(modalState)"
    }
    if let configState = context.configState {
      return "config:\(configState)"
    }
    if let keymapState = context.keymapState {
      return "keymap:\(keymapState)"
    }
    if let activePanelMode = context.activePanelMode {
      return "panel:\(activePanelMode.rawValue)"
    }
    if let focusedPane = context.keyboardOwnerPane {
      return "pane:\(focusedPane.kind.rawValue)"
    }
    return "unknown"
  }

  func testShellCWDMetadataInvalidatesProjectionAndLocalControlFreshness() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    var projectionRefreshCount = 0
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceProjectionInvalidationObserver: {
        projectionRefreshCount += 1
      },
      localSnippetStore: SnippetStore(database: database),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let workspace = try XCTUnwrap(runtime.workspaceStore.selectedWorkspace)
    let tab = try XCTUnwrap(workspace.tabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    let address = try Self.localControlAddress(
      workspace: workspace.id,
      tab: tab.id,
      pane: paneID,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: runtime.localControlRuntimeIdentity.contextGeneration
    )
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: runtime.workspaceStore,
        identity: runtime.localControlRuntimeIdentity
      ),
      dispatcher: runtime.commandRoutingRuntime.dispatcher
    )

    adapter.emitMetadata(paneID, .workingDirectory(directory.path))

    XCTAssertEqual(projectionRefreshCount, 1)
    XCTAssertNil(runtime.currentActionContext().keyboardOwnerPane)
    XCTAssertEqual(
      runtime.currentActionContext().commandDeliveryTargetPane?.localCWD, directory.path)
    XCTAssertEqual(
      runtime.localControlRuntimeIdentity.contextGeneration,
      address.contextGeneration! + 1
    )
    let stale = bridge.normalizedAction(
      requestID: "stale-shell-cwd",
      address: address,
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )
    guard case .failure(let failure) = stale else {
      return XCTFail("Expected shell cwd mutation to stale the captured local-control address")
    }
    XCTAssertEqual(failure.code, .staleRequest)
    XCTAssertEqual(failure.diagnosticCode, "context_generation_mismatch")
  }

  func testShellCWDMetadataRefreshesOpenCommandPaletteContext() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))

    adapter.emitMetadata(paneID, .workingDirectory(directory.path))

    let openedContext = try XCTUnwrap(runtime.commandPaletteController.openedContext)
    XCTAssertEqual(openedContext.focusedWindowID, "window-1")
    XCTAssertNil(openedContext.keyboardOwnerPane)
    XCTAssertEqual(openedContext.selectedPane?.localCWD, directory.path)
    XCTAssertEqual(openedContext.commandDeliveryTargetPane?.localCWD, directory.path)
    XCTAssertEqual(openedContext.lastTerminalLikePane?.localCWD, directory.path)
    XCTAssertEqual(
      openedContext.commandDeliveryTargetPane?.resolvedTerminalContext?.localCWD, directory.path)
    XCTAssertEqual(
      openedContext.commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource, .shellReported)
  }

  func testTerminalContextProviderMutationRefreshesOpenCommandPaletteContext() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)

    runtime.commandPaletteController.open(
      context: runtime.currentActionContext(focusedWindowID: "window-1"))

    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-1",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970
      ),
      for: paneID
    )

    let openedContext = try XCTUnwrap(runtime.commandPaletteController.openedContext)
    XCTAssertEqual(openedContext.focusedWindowID, "window-1")
    XCTAssertNil(openedContext.keyboardOwnerPane)
    XCTAssertEqual(openedContext.selectedPane?.localCWD, directory.path)
    XCTAssertEqual(openedContext.commandDeliveryTargetPane?.localCWD, directory.path)
    XCTAssertEqual(openedContext.lastTerminalLikePane?.localCWD, directory.path)
    XCTAssertEqual(
      openedContext.commandDeliveryTargetPane?.resolvedTerminalContext?.localCWD, directory.path)
    XCTAssertEqual(
      openedContext.commandDeliveryTargetPane?.resolvedTerminalContext?.cwdSource, .nvimPlugin)
  }

  private static func localControlAddress(
    workspace: WorkspaceID,
    tab: WorkspaceTabID,
    pane: PaneContentID,
    appBootID: String,
    contextGeneration: Int
  ) throws -> LocalControlAddress {
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "shell-cwd-freshness",
      "source": ["kind": "helper", "tool": "tests"],
      "address": [
        "window": "window:main",
        "workspace": "workspace:\(workspace.rawValue)",
        "workspace_tab": "tab:\(tab.rawValue)",
        "pane": "pane:\(pane.rawValue)",
        "origin_workspace": "workspace:\(workspace.rawValue)",
        "origin_workspace_tab": "tab:\(tab.rawValue)",
        "origin_pane": "pane:\(pane.rawValue)",
        "app_boot_id": appBootID,
        "context_generation": contextGeneration,
      ],
      "intent": ["kind": "app.ping"],
    ]
    let data = try JSONSerialization.data(withJSONObject: envelope)
    return try XCTUnwrap(LocalControlRequest.decode(from: data).address)
  }

  func testObservedFocusStillRoutesThroughPaneFocus() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        onObservedFocus: { paneContentID in
          let request = ActionRequest(
            id: "pane.focus",
            payload: [
              "workspace_tab_id": .string("tab-1"),
              "pane_id": .string(paneContentID.rawValue),
            ]
          )
          _ = runtime.actionDispatcher.dispatch(
            request,
            context: runtime.currentActionContext(focusedWindowID: "window-1")
          )
        }
      )
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    adapter.emitObservedFocus("pane-2", focused: true)

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID,
      "pane-2"
    )
  }

  func testSurfaceFocusTransitionRecordsPreviousAndCurrentLocalControlFocus() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionFocusTransition: { previouslyFocusedPaneID in
        runtime.recordObservedSessionFocusMutation(
          reason: "pane.focus",
          previouslyFocusedPaneID: previouslyFocusedPaneID
        )
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
    let initialGeneration = runtime.localControlRuntimeIdentity.contextGeneration

    XCTAssertEqual(surface.performFocus(paneContentID: "pane-2"), .succeeded)

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertEqual(runtime.localControlRuntimeIdentity.contextGeneration, initialGeneration + 1)
    XCTAssertEqual(
      runtime.localControlRuntimeIdentity.focusObservation(for: "pane-1")?.paneID, "pane-1")
    XCTAssertEqual(
      runtime.localControlRuntimeIdentity.focusObservation(for: "pane-2")?.paneID, "pane-2")
  }

  func testDuplicateShortcutActionBindingsDoNotCrashRuntimeBootstrap() throws {
    let database = try Self.migratedDatabase()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-p"),
          value: .action("command_palette.open", payload: [:])
        ),
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-shift-p"),
          value: .action("command_palette.open", payload: [:])
        ),
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    XCTAssertNoThrow(
      try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: database,
        runtimeTraceRecorder: Self.testTraceRecorder(),
        copyToPasteboard: { _ in }
      ))
  }

  func testRootSearchContextIncludesSelectedPaneAndPanelContexts() {
    let selectedPane = PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        selectedPane: selectedPane,
        deliveryTargetPane: selectedPane,
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRootSearchContextIncludesTerminalLikeContextsForSSHTerminalPane() {
    let selectedPane = PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "ssh")
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        selectedPane: selectedPane,
        deliveryTargetPane: selectedPane,
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.sshPane, .terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRuntimeRecordsShortcutDiagnosticsAtLaunch() throws {
    let database = try Self.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-y"),
          value: .action("missing.action", payload: [:])
        )
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      recorder: recorder
    )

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

  func testRuntimeStartupCommandRoutingSpanIsChildOfRuntimeSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )

    let runtimeRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.runtime"
    )
    let commandRoutingRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.command_routing"
    )

    let runtimeTraceID = try XCTUnwrap(runtimeRecord["traceId"] as? String)
    let runtimeSpanID = try XCTUnwrap(runtimeRecord["spanId"] as? String)
    let commandRoutingTraceID = try XCTUnwrap(commandRoutingRecord["traceId"] as? String)
    let commandRoutingParentSpanID = try XCTUnwrap(commandRoutingRecord["parentSpanId"] as? String)

    XCTAssertEqual(runtimeTraceID, commandRoutingTraceID)
    XCTAssertEqual(runtimeSpanID, commandRoutingParentSpanID)
  }
}

private final class StubRuntimeSetupLocalControlEndpoint: LocalControlEndpointLifecycle {
  let socketPath: String
  private(set) var didStop = false

  init(socketPath: String) {
    self.socketPath = socketPath
  }

  func stop() {
    didStop = true
  }
}
