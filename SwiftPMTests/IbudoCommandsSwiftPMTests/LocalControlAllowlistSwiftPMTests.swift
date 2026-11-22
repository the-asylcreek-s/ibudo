import IbudoCore
import Testing

@testable import IbudoCommands

struct LocalControlAllowlistSwiftPMTests {
  @Test
  func transferWritesRequireInAppApproval() throws {
    let registry = try ActionRegistry.builtIns()
    for id: ActionID in ["transfer.start", "transfer.start_replace"] {
      #expect(LocalControlActionAllowlist.decision(for: id, registry: registry)
        == .allowed(canonicalID: id))
      #expect(LocalControlActionAllowlist.requiresInAppApproval(actionID: id))
    }
    #expect(LocalControlActionAllowlist.allows(actionID: "transfer.cancel", registry: registry))
    #expect(LocalControlActionAllowlist.allowsEndpointIntent(.transferStatus))
  }

  @Test
  func profileConnectionReplacesManualCreation() throws {
    let registry = try ActionRegistry.builtIns()
    #expect(
      LocalControlActionAllowlist.decision(for: "ssh.connect_profile", registry: registry)
        == .allowed(canonicalID: "ssh.connect_profile"))
    for actionID in ["ssh.new_pane", "ssh.open_new_pane_modal"] as [ActionID] {
      #expect(!LocalControlActionAllowlist.allowedActionIDs.contains(actionID))
      guard case .rejected = LocalControlActionAllowlist.decision(for: actionID, registry: registry)
      else {
        Issue.record("Retired manual creation action was allowed")
        continue
      }
    }
  }

  @Test
  func includedActionIDsAreAcceptedWhenRegistered() throws {
    let registry = try ActionRegistry(
      descriptors: LocalControlActionAllowlist.allowedActionIDs.map { Self.descriptor(id: $0) }
    )

    for actionID in LocalControlActionAllowlist.allowedActionIDs {
      let decision = LocalControlActionAllowlist.decision(for: actionID, registry: registry)

      guard case .allowed(let canonicalID) = decision else {
        Issue.record("Expected action to be allowed")
        continue
      }
      expectEqual(canonicalID, actionID)
    }
  }

  @Test
  func workspaceDeletionRequiresLocalControlConfirmation() throws {
    let registry = try ActionRegistry.builtIns()
    #expect(LocalControlActionAllowlist.allows(actionID: "workspace.delete", registry: registry))
    #expect(
      LocalControlActionAllowlist.requiresConfirmation(
        actionID: "workspace.delete", registry: registry))
    let result = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("test")]),
      requestID: "delete",
      dispatcher: ActionDispatcher(registry: registry),
      context: ActionContextSnapshot()
    )
    #expect(result.error?.code == .confirmationRequired)
  }

  @Test
  func endpointReadIntentsAreAccepted() {
    for intent in [
      LocalControlEndpointIntent.appPing,
      .appIdentify,
      .appCapabilities,
      .actionsList,
      .contextCurrent,
      .operationStatus,
      .nvimRegister,
      .nvimUpdate,
      .nvimHeartbeat,
      .nvimUnregister,
      .tmuxRegister,
      .tmuxUpdate,
      .tmuxHeartbeat,
      .tmuxUnregister,
    ] {
      expectTrue(LocalControlActionAllowlist.allowsEndpointIntent(intent))
    }
  }

  @Test
  func nvimActionsAreTheOnlyNewToolActionsAllowlisted() throws {
    let registry = try ActionRegistry(
      descriptors: [
        Self.descriptor(id: "tool.nvim.open_file"),
        Self.descriptor(id: "tool.nvim.open_file_in_ibudo"),
        Self.descriptor(id: "file_preview.open"),
        Self.descriptor(id: "browser.open_url"),
        Self.descriptor(id: "browser.back"),
        Self.descriptor(id: "tool.tmux.open_file"),
        Self.descriptor(id: "navigation.move"),
        Self.descriptor(id: "tool.tmux.move_left"),
        Self.descriptor(id: "tool.tmux.move_right"),
        Self.descriptor(id: "tool.tmux.move_up"),
        Self.descriptor(id: "tool.tmux.move_down"),
        Self.descriptor(id: "tool.nvim.move_left"),
        Self.descriptor(id: "tool.nvim.move_right"),
        Self.descriptor(id: "tool.nvim.move_up"),
        Self.descriptor(id: "tool.nvim.move_down"),
      ]
    )

    expectEqual(
      LocalControlActionAllowlist.decision(for: "tool.nvim.open_file", registry: registry),
      .allowed(canonicalID: "tool.nvim.open_file")
    )
    expectEqual(
      LocalControlActionAllowlist.decision(for: "tool.nvim.open_file_in_ibudo", registry: registry),
      .allowed(canonicalID: "tool.nvim.open_file_in_ibudo")
    )
    expectEqual(
      LocalControlActionAllowlist.decision(for: "file_preview.open", registry: registry),
      .rejected(.notAllowlisted(canonicalID: "file_preview.open"))
    )
    expectEqual(
      LocalControlActionAllowlist.decision(for: "browser.open_url", registry: registry),
      .rejected(.notAllowlisted(canonicalID: "browser.open_url"))
    )
    expectEqual(
      LocalControlActionAllowlist.decision(for: "browser.back", registry: registry),
      .rejected(.notAllowlisted(canonicalID: "browser.back"))
    )
    expectEqual(
      LocalControlActionAllowlist.decision(for: "tool.tmux.open_file", registry: registry),
      .rejected(.notAllowlisted(canonicalID: "tool.tmux.open_file"))
    )
    for actionID in [
      "navigation.move",
      "tool.tmux.move_left",
      "tool.tmux.move_right",
      "tool.tmux.move_up",
      "tool.tmux.move_down",
      "tool.nvim.move_left",
      "tool.nvim.move_right",
      "tool.nvim.move_up",
      "tool.nvim.move_down",
    ] {
      expectEqual(
        LocalControlActionAllowlist.decision(for: ActionID(actionID), registry: registry),
        .rejected(.notAllowlisted(canonicalID: ActionID(actionID)))
      )
    }
  }

  @Test
  func excludedRegisteredActionsAreRejectedBeforeDispatch() throws {
    let executed = ExecutionProbe()
    let excluded: [ActionID] = [
      "file_preview.open",
      "browser.open_url",
      "browser.back",
      "browser.forward",
      "browser.reload",
      "browser.copy_url",
      "browser.open_externally",
      "browser.focus_webview",
      "browser.focus_address_bar",
      "file_tree.open_preview",
      "file_tree.refresh",
      "file_tree.copy_path",
      "file_tree.copy_relative_path",
      "file_tree.reveal_in_finder",
      "file_tree.open_externally",
      "file_tree.toggle_dotfiles",
      "file_tree.toggle_noise",
      "git.open",
      "git.fetch",
      "git.pull",
      "git.push",
      "git.publish",
      "terminal.clear",
      "terminal_config.set_default_profile",
      "session_restore.reset",
      "github.refresh_pull_requests",
      "github.select_pull_request_list",
      "github.open_create_pull_request_modal",
      "github.create_pull_request",
      "github.open_pull_request",
      "github.checkout_pull_request",
      "github.close_pull_request",
      "github.open_merge_pull_request_modal",
      "github.merge_pull_request",
    ]
    let registry = try ActionRegistry(
      descriptors: excluded.map { actionID in
        Self.descriptor(id: actionID) { request, _, _ in
          executed.markExecuted()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      }
    )
    let dispatcher = ActionDispatcher(registry: registry)

    for actionID in excluded {
      let response = LocalControlActionAllowlist.dispatch(
        ActionRequest(id: actionID),
        requestID: actionID.rawValue,
        dispatcher: dispatcher,
        context: ActionContextSnapshot()
      )

      expectFalse(executed.didExecute)
      expectEqual(response.error?.code, .actionUnavailable)
      expectEqual(response.error?.diagnosticCode, "action_not_allowlisted")
    }
  }

  @Test
  func directionalPaneFocusActionsAreExposedToLocalControl() throws {
    let actionIDs: [ActionID] = [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ]
    let registry = try ActionRegistry(
      descriptors: actionIDs.map { Self.descriptor(id: $0) }
    )

    for actionID in actionIDs {
      expectTrue(LocalControlActionAllowlist.allowedActionIDs.contains(actionID))
      expectEqual(
        LocalControlActionAllowlist.decision(for: actionID, registry: registry),
        .allowed(canonicalID: actionID)
      )
    }
  }

  @Test
  func unknownActionMapsToUnknownActionEnvelope() throws {
    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "missing.action"),
      requestID: "req_unknown",
      dispatcher: ActionDispatcher(registry: try ActionRegistry(descriptors: [])),
      context: ActionContextSnapshot()
    )

    expectEqual(response.ok, false)
    expectEqual(response.error?.code, .unknownAction)
    expectEqual(response.error?.diagnosticCode, "unknown_action")
  }

  @Test
  func registeredButNonAllowlistedActionMapsToActionUnavailableEnvelope() throws {
    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "git.open"),
      requestID: "req_non_allowlisted",
      dispatcher: ActionDispatcher(
        registry: try ActionRegistry(descriptors: [Self.descriptor(id: "git.open")])
      ),
      context: ActionContextSnapshot()
    )

    expectEqual(response.ok, false)
    expectEqual(response.error?.code, .actionUnavailable)
    expectEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

  @Test
  func aliasIsAcceptedOnlyWhenCanonicalActionIDIsAllowlisted() throws {
    let registry = try ActionRegistry(
      descriptors: [Self.descriptor(id: "pane.focus")],
      deprecatedAliases: ["pane.select": "pane.focus"]
    )

    let decision = LocalControlActionAllowlist.decision(for: "pane.select", registry: registry)

    guard case .allowed(let canonicalID) = decision else {
      Issue.record("Expected alias to resolve to allowlisted canonical action")
      return
    }
    expectEqual(canonicalID, "pane.focus")
  }

  @Test
  func aliasIsRejectedWhenOnlyAliasSpellingLooksAllowlisted() throws {
    let registry = try ActionRegistry(
      descriptors: [Self.descriptor(id: "git.open")],
      deprecatedAliases: ["pane.focus": "git.open"]
    )

    let decision = LocalControlActionAllowlist.decision(for: "pane.focus", registry: registry)

    expectEqual(decision, .rejected(.notAllowlisted(canonicalID: "git.open")))
  }

  @Test
  func succeededDispatchMapsToSuccessEnvelopeWithReceiptAndTargets() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [
          Self.descriptor(id: "pane.focus") { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        ]
      ))

    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "pane.focus"),
      requestID: "req_success",
      dispatcher: dispatcher,
      context: ActionContextSnapshot(),
      canonicalTargetHandles: ["pane": "pane:pane-1"]
    )

    expectEqual(response.ok, true)
    expectEqual(
      response.data?["receipt"],
      Optional(LocalControlJSONValue.object(["action_id": .string("pane.focus")]))
    )
    expectEqual(response.target, ["pane": "pane:pane-1"])
  }

  @Test
  func unavailableAndHiddenAvailabilityMapToActionUnavailableEnvelope() throws {
    let unavailable = ActionUnavailable(reason: "No pane.", diagnosticCode: "missing_pane")
    let hidden = ActionUnavailable(reason: "Hidden.", diagnosticCode: "hidden_pane")

    let unavailableResponse = LocalControlResponse.localControlAvailabilityResponse(
      requestID: "req_unavailable",
      actionID: "pane.focus",
      availability: .unavailable(unavailable)
    )
    let hiddenResponse = LocalControlResponse.localControlAvailabilityResponse(
      requestID: "req_hidden",
      actionID: "pane.focus",
      availability: .hidden(hidden)
    )

    expectEqual(unavailableResponse.error?.code, .actionUnavailable)
    expectEqual(unavailableResponse.error?.diagnosticCode, "missing_pane")
    expectEqual(hiddenResponse.error?.code, .actionUnavailable)
    expectEqual(hiddenResponse.error?.diagnosticCode, "hidden_pane")
  }

  @Test
  func invalidPayloadMapsToInvalidPayloadEnvelope() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [
          Self.descriptor(
            id: "pane.rename",
            payloadSchema: ActionPayloadSchema(fields: ["title": ActionPayloadField(.string)])
          )
        ]
      ))

    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "pane.rename", payload: ["title": .bool(true)]),
      requestID: "req_invalid_payload",
      dispatcher: dispatcher,
      context: ActionContextSnapshot()
    )

    expectEqual(response.error?.code, .invalidPayload)
    expectEqual(response.error?.diagnosticCode, "invalid_payload")
  }

  @Test
  func confirmationRequiredMapsWithoutAutoConfirming() throws {
    let executed = ExecutionProbe()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [
          Self.descriptor(
            id: "workspace_tab.close",
            sideEffects: [.mutatesSession],
            requiresConfirmation: true
          ) { request, _, _ in
            executed.markExecuted()
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        ]
      ))

    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "workspace_tab.close"),
      requestID: "req_confirmation",
      dispatcher: dispatcher,
      context: ActionContextSnapshot()
    )

    expectFalse(executed.didExecute)
    expectEqual(response.error?.code, .confirmationRequired)
    expectEqual(response.error?.diagnosticCode, "confirmation_required")
  }

  @Test
  func unexpectedDispatchFailureMapsToInternalErrorEnvelope() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [
          Self.descriptor(id: "pane.focus") { request, _, _ in
            .failed(
              ActionDispatchFailure(
                message: "Unexpected failure.",
                diagnostic: ActionDispatchDiagnostic(
                  actionID: request.id,
                  domain: .system,
                  severity: .error,
                  recovery: .retryable,
                  message: "Unexpected failure.",
                  diagnosticCode: "test_unexpected_failure"
                )
              )
            )
          }
        ]
      ))

    let response = LocalControlActionAllowlist.dispatch(
      ActionRequest(id: "pane.focus"),
      requestID: "req_failure",
      dispatcher: dispatcher,
      context: ActionContextSnapshot()
    )

    expectEqual(response.error?.code, .internalError)
    expectEqual(response.error?.diagnosticCode, "test_unexpected_failure")
  }

  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    handler: @escaping ActionHandler = { request, _, _ in
      .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Action",
      category: .system,
      context: .workspace,
      payloadSchema: payloadSchema,
      sideEffects: sideEffects,
      requiresConfirmation: requiresConfirmation,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: handler
    )
  }
}
