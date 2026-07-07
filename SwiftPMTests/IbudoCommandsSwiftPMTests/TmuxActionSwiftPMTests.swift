import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct TmuxActionSwiftPMTests {
  @Test
  func descriptorsRegisterTmuxActionsWithRequiredPayloadSchemas() throws {
    let registry = try ActionRegistry.builtIns(tmuxActions: Self.handlers())

    let selectSession = try #require(registry.descriptor(for: "tool.tmux.select_session"))
    let selectWindow = try #require(registry.descriptor(for: "tool.tmux.select_window"))
    let selectPane = try #require(registry.descriptor(for: "tool.tmux.select_pane"))

    expectEqual(selectSession.category, .terminal)
    expectEqual(selectSession.context, .terminalPane)
    expectEqual(
      selectSession.payloadSchema.fields,
      [
        "tmux_session_id": ActionPayloadField(.string),
        "pane_id": ActionPayloadField(.string, required: false),
      ])
    expectTrue(selectSession.sideEffects.contains(.mutatesExternalState))
    expectFalse(selectSession.requiresConfirmation)
    expectFalse(selectSession.recordsActivity)

    expectEqual(selectWindow.category, .terminal)
    expectEqual(selectWindow.context, .terminalPane)
    expectEqual(
      selectWindow.payloadSchema.fields,
      [
        "tmux_window_id": ActionPayloadField(.string),
        "pane_id": ActionPayloadField(.string, required: false),
      ])
    expectTrue(selectWindow.sideEffects.contains(.mutatesExternalState))
    expectFalse(selectWindow.requiresConfirmation)
    expectFalse(selectWindow.recordsActivity)

    expectEqual(selectPane.category, .terminal)
    expectEqual(selectPane.context, .terminalPane)
    expectEqual(
      selectPane.payloadSchema.fields,
      [
        "tmux_pane_id": ActionPayloadField(.string),
        "pane_id": ActionPayloadField(.string, required: false),
      ])
    expectTrue(selectPane.sideEffects.contains(.mutatesExternalState))
    expectFalse(selectPane.requiresConfirmation)
    expectFalse(selectPane.recordsActivity)
  }

  @Test
  func builtInRegistryIncludesTmuxActionsAndGenericRootSearchExcludesThem() throws {
    let registry = try ActionRegistry.builtIns(tmuxActions: Self.handlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: Self.contextWithFocusedTerminal(),
        activeContexts: [.terminalPane, .workspace],
        paletteOpen: false
      ))
    let actionIDs = Set(rows.compactMap(\.actionID).map(\.rawValue))

    expectNotNil(registry.descriptor(for: "tool.tmux.select_session"))
    expectNotNil(registry.descriptor(for: "tool.tmux.select_window"))
    expectNotNil(registry.descriptor(for: "tool.tmux.select_pane"))
    expectFalse(actionIDs.contains("tool.tmux.select_session"))
    expectFalse(actionIDs.contains("tool.tmux.select_window"))
    expectFalse(actionIDs.contains("tool.tmux.select_pane"))
  }

  @Test
  func dispatcherSchemaRejectsWrongTypesMissingRequiredAndUnknownKeysBeforeHandler() throws {
    let recorder = Recorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(tmuxActions: Self.handlers(recorder: recorder))
    )
    let context = Self.contextWithFocusedTerminal()

    let wrongType = dispatcher.dispatch(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .number(1)]),
      context: context
    )
    let missing = dispatcher.dispatch(
      ActionRequest(id: "tool.tmux.select_window"),
      context: context
    )
    let unknown = dispatcher.dispatch(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%1"), "unexpected": .string("value")]
      ),
      context: context
    )

    Self.expectInvalidPayload(wrongType)
    Self.expectInvalidPayload(missing)
    Self.expectInvalidPayload(unknown)
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func handlerValidationRejectsEmptyAndMalformedTmuxIDsBeforeInjectedClosures() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = Self.contextWithFocusedTerminal()

    let emptySession = handlers.selectSession(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .string("")]),
      context
    )
    let malformedWindow = handlers.selectWindow(
      ActionRequest(id: "tool.tmux.select_window", payload: ["tmux_window_id": .string("$1")]),
      context
    )
    let malformedPane = handlers.selectPane(
      ActionRequest(id: "tool.tmux.select_pane", payload: ["tmux_pane_id": .string("@1")]),
      context
    )

    Self.expectTmuxFailure(emptySession, code: "invalid_tmux_session_id")
    Self.expectTmuxFailure(malformedWindow, code: "invalid_tmux_window_id")
    Self.expectTmuxFailure(malformedPane, code: "invalid_tmux_pane_id")
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func handlerValidationRejectsMalformedAddressedPaneIDBeforeInjectedClosures() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = Self.contextWithFocusedTerminal()

    let emptyPaneID = handlers.selectSession(
      ActionRequest(
        id: "tool.tmux.select_session",
        payload: ["tmux_session_id": .string("$1"), "pane_id": .string("")]
      ),
      context
    )
    let nonStringPaneID = handlers.selectWindow(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@1"), "pane_id": .bool(true)]
      ),
      context
    )

    Self.expectTmuxFailure(emptyPaneID, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(nonStringPaneID, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func handlerValidationRejectsMissingAndStalePaneContextBeforeInjectedClosures() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let noTerminal = handlers.selectSession(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .string("$1")]),
      ActionContextSnapshot()
    )
    let staleAddressedPane = handlers.selectWindow(
      ActionRequest(
        id: "tool.tmux.select_window",
        payload: ["tmux_window_id": .string("@1"), "pane_id": .string("stale-pane")]
      ),
      Self.contextWithFocusedTerminal()
    )
    let sshPane = handlers.selectPane(
      ActionRequest(
        id: "tool.tmux.select_pane",
        payload: ["tmux_pane_id": .string("%1"), "pane_id": .string("ssh-pane")]
      ),
      ActionContextSnapshot(
        deliveryTargetPane: PaneActionContext(
          id: "ssh-pane",
          index: 0,
          kind: .sshTerminal,
          title: "SSH"
        ))
    )

    Self.expectTmuxFailure(noTerminal, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(staleAddressedPane, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(sshPane, code: TmuxTerminalContextDiagnosticCode.unsupportedPaneKind.rawValue)
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func handlerValidationRejectsUnavailableOrStaleTmuxProviderBeforeInjectedClosures() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let unavailable = handlers.selectSession(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .string("$1")]),
      Self.contextWithFocusedTerminal(
        tmux: TmuxTerminalContextProviderSnapshot(
          status: .unavailable,
          tmuxCapabilities: [.selectSession]
        ))
    )
    let stale = handlers.selectWindow(
      ActionRequest(id: "tool.tmux.select_window", payload: ["tmux_window_id": .string("@1")]),
      Self.contextWithFocusedTerminal(
        tmux: TmuxTerminalContextProviderSnapshot(
          status: .stale,
          tmuxCapabilities: [.selectWindow]
        ))
    )

    Self.expectTmuxFailure(unavailable, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(stale, code: TmuxTerminalContextDiagnosticCode.staleContext.rawValue)
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func handlerValidationRejectsMissingTmuxCapabilityBeforeInjectedClosures() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    let missingSessionCapability = handlers.selectSession(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .string("$1")]),
      Self.contextWithFocusedTerminal(tmuxCapabilities: [.selectWindow, .selectPane])
    )
    let missingWindowCapability = handlers.selectWindow(
      ActionRequest(id: "tool.tmux.select_window", payload: ["tmux_window_id": .string("@1")]),
      Self.contextWithFocusedTerminal(tmuxCapabilities: [.selectSession, .selectPane])
    )
    let missingPaneCapability = handlers.selectPane(
      ActionRequest(id: "tool.tmux.select_pane", payload: ["tmux_pane_id": .string("%1")]),
      Self.contextWithFocusedTerminal(tmuxCapabilities: [.selectSession, .selectWindow])
    )

    Self.expectTmuxFailure(missingSessionCapability, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(missingWindowCapability, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    Self.expectTmuxFailure(missingPaneCapability, code: TmuxTerminalContextDiagnosticCode.invalidContext.rawValue)
    expectTrue(recorder.selectSessionRequests.isEmpty)
    expectTrue(recorder.selectWindowRequests.isEmpty)
    expectTrue(recorder.selectPaneRequests.isEmpty)
  }

  @Test
  func injectedHandlersReceiveParsedRequestsAndCapturedContext() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)
    let context = Self.contextWithFocusedTerminal(paneID: "terminal-1")

    let session = handlers.selectSession(
      ActionRequest(
        id: "tool.tmux.select_session",
        payload: ["tmux_session_id": .string("$2"), "pane_id": .string("terminal-1")]
      ),
      context
    )
    let window = handlers.selectWindow(
      ActionRequest(id: "tool.tmux.select_window", payload: ["tmux_window_id": .string("@3")]),
      context
    )
    let pane = handlers.selectPane(
      ActionRequest(id: "tool.tmux.select_pane", payload: ["tmux_pane_id": .string("%4")]),
      context
    )

    expectEqual(session, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_session")))
    expectEqual(window, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_window")))
    expectEqual(pane, .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_pane")))
    expectEqual(recorder.selectSessionRequests, [
      TmuxSelectSessionRequest(tmuxSessionID: "$2", paneID: "terminal-1")
    ])
    expectEqual(recorder.selectWindowRequests, [
      TmuxSelectWindowRequest(tmuxWindowID: "@3", paneID: "terminal-1")
    ])
    expectEqual(recorder.selectPaneRequests, [
      TmuxSelectPaneRequest(tmuxPaneID: "%4", paneID: "terminal-1")
    ])
    expectEqual(recorder.contexts.map(\.commandDeliveryTargetPane?.id.rawValue), ["terminal-1", "terminal-1", "terminal-1"])
  }

  @Test
  func omittedPaneIDResolvesFocusedLocalTerminalThenLastTerminalLikeContext() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder: recorder)

    _ = handlers.selectSession(
      ActionRequest(id: "tool.tmux.select_session", payload: ["tmux_session_id": .string("$1")]),
      Self.contextWithFocusedTerminal(paneID: "focused-terminal", lastTerminalID: "last-terminal")
    )
    _ = handlers.selectWindow(
      ActionRequest(id: "tool.tmux.select_window", payload: ["tmux_window_id": .string("@1")]),
      ActionContextSnapshot(
        deliveryTargetPane: PaneActionContext(
          id: "preview",
          index: 0,
          kind: .filePreview,
          title: "Preview"
        ),
        lastTerminalLikePane: TerminalLikeActionContext(
          id: "last-terminal",
          localCWD: "/repo",
          resolvedTerminalContext: Self.resolved(paneID: "last-terminal")
        )
      )
    )

    expectEqual(recorder.selectSessionRequests.map(\.paneID), ["focused-terminal"])
    expectEqual(recorder.selectWindowRequests.map(\.paneID), ["last-terminal"])
  }

  @Test
  func unavailableRuntimeMapsToStableTmuxDiagnosticCode() {
    let dispatcher = ActionDispatcher(registry: try! ActionRegistry.builtIns())
    let context = Self.contextWithFocusedTerminal()

    let result = dispatcher.dispatch(
      ActionRequest(id: "tool.tmux.select_pane", payload: ["tmux_pane_id": .string("%1")]),
      context: context
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Tmux runtime is not available.",
          diagnosticCode: TmuxTerminalContextDiagnosticCode.missing.rawValue
        )))
  }

  private static func handlers(recorder: Recorder = Recorder()) -> TmuxActionHandlers {
    TmuxActionHandlers(
      selectSession: recorder.selectSession,
      selectWindow: recorder.selectWindow,
      selectPane: recorder.selectPane
    )
  }

  private static func contextWithFocusedTerminal(
    paneID: PaneContentID = "terminal-1",
    lastTerminalID: PaneContentID? = nil,
    tmux: TmuxTerminalContextProviderSnapshot? = nil,
    tmuxCapabilities: [TmuxTerminalContextSwitchCapability] = [.selectSession, .selectWindow, .selectPane]
  ) -> ActionContextSnapshot {
    ActionContextSnapshot(
      deliveryTargetPane: PaneActionContext(
        id: paneID,
        index: 0,
        kind: .terminal,
        title: "Terminal",
        localCWD: "/repo",
        resolvedTerminalContext: Self.resolved(
          paneID: paneID,
          tmux: tmux ?? Self.tmux(capabilities: tmuxCapabilities)
        )
      ),
      lastTerminalLikePane: lastTerminalID.map {
        TerminalLikeActionContext(
          id: $0,
          localCWD: "/repo",
          resolvedTerminalContext: Self.resolved(paneID: $0)
        )
      }
    )
  }

  private static func resolved(
    paneID: PaneContentID,
    tmux: TmuxTerminalContextProviderSnapshot = Self.tmux()
  ) -> ResolvedTerminalContextSnapshot {
    ResolvedTerminalContextSnapshot(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      paneContentID: paneID,
      paneKind: .terminal,
      resolvedAt: Date(timeIntervalSince1970: 1),
      localCWD: "/repo",
      cwdSource: .tmuxActivePane,
      tmux: tmux
    )
  }

  private static func tmux(
    capabilities: [TmuxTerminalContextSwitchCapability] = [.selectSession, .selectWindow, .selectPane]
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      tmuxCapabilities: capabilities
    )
  }

  private static func expectInvalidPayload(_ result: ActionDispatchResult) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected invalid payload failure")
      return
    }
    expectEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
  }

  private static func expectTmuxFailure(_ result: ActionDispatchResult, code: String) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected tmux failure")
      return
    }
    expectEqual(failure.diagnostic.domain, .terminal)
    expectEqual(failure.diagnostic.diagnosticCode, code)
  }

  private final class Recorder: @unchecked Sendable {
    var selectSessionRequests: [TmuxSelectSessionRequest] = []
    var selectWindowRequests: [TmuxSelectWindowRequest] = []
    var selectPaneRequests: [TmuxSelectPaneRequest] = []
    var contexts: [ActionContextSnapshot] = []

    func selectSession(
      _ request: TmuxSelectSessionRequest,
      _ context: ActionContextSnapshot
    ) -> ActionDispatchResult {
      selectSessionRequests.append(request)
      contexts.append(context)
      return .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_session"))
    }

    func selectWindow(
      _ request: TmuxSelectWindowRequest,
      _ context: ActionContextSnapshot
    ) -> ActionDispatchResult {
      selectWindowRequests.append(request)
      contexts.append(context)
      return .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_window"))
    }

    func selectPane(
      _ request: TmuxSelectPaneRequest,
      _ context: ActionContextSnapshot
    ) -> ActionDispatchResult {
      selectPaneRequests.append(request)
      contexts.append(context)
      return .succeeded(ActionDispatchReceipt(actionID: "tool.tmux.select_pane"))
    }
  }
}
