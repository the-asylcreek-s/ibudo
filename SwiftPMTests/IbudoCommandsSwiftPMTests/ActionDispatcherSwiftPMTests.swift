import IbudoCore
import Testing

@testable import IbudoCommands

struct ActionDispatcherSwiftPMTests {
  @Test @MainActor
  func asyncHandlerExecutesThroughDispatcher() async throws {
    let executed = ExecutionProbe()
    let wrapped = ExecutionProbe()
    let descriptor = ActionDescriptor(
      id: "ssh.connect_profile",
      title: "Connect SSH Profile",
      category: .ssh,
      context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: [
        "profile_id": ActionPayloadField(.string)
      ]),
      sideEffects: [.mutatesSession],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      asyncHandler: { request, _, _, execute in
        execute {
          expectTrue(wrapped.didExecute)
          executed.markExecuted()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      },
      handler: { _, _, _ in
        Issue.record("Synchronous handler should not execute during asynchronous dispatch.")
        return .unavailable(
          ActionUnavailable(reason: "Use async dispatch.", diagnosticCode: "async_required")
        )
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = try await dispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string("11111111-2222-3333-4444-555555555555")]
      ),
      context: ActionContextSnapshot(),
      execute: { operation in
        wrapped.markExecuted()
        return operation()
      }
    )

    expectTrue(executed.didExecute)
    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
  }

  @Test @MainActor
  func unavailableAsyncActionDoesNotBypassAvailabilityByDefault() async throws {
    let executed = ExecutionProbe()
    let unavailable = ActionUnavailable(
      reason: "No focused pane is available.",
      diagnosticCode: "missing_focused_pane"
    )
    let descriptor = ActionDescriptor(
      id: "test.async",
      title: "Async",
      category: .system,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .unavailable(unavailable) },
      asyncHandler: { request, _, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      handler: { _, _, _ in
        Issue.record("Unavailable action must not execute its synchronous handler.")
        return .succeeded(ActionDispatchReceipt(actionID: "test.async"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = try await dispatcher.dispatchAsync(
      ActionRequest(id: descriptor.id),
      context: ActionContextSnapshot()
    )

    expectFalse(executed.didExecute)
    expectEqual(result, ActionDispatchResult.unavailable(unavailable))
  }

  @Test
  func unknownActionReturnsFailure() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: []))

    let result = dispatcher.dispatch(
      ActionRequest(id: "missing.action"), context: ActionContextSnapshot())

    guard case .failed(let failure) = result else {
      Issue.record("Expected failed result")
      return
    }
    expectEqual(failure.message, "Unknown action: missing.action")
    expectEqual(failure.diagnostic.domain, .system)
    expectEqual(failure.diagnostic.severity, .error)
    expectEqual(failure.diagnostic.recovery, .needsUserAction)
    expectEqual(failure.diagnostic.diagnosticCode, "unknown_action")
  }

  @Test
  func invalidPayloadUnknownKeyDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
      handler: { _, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["unexpected": .string("selection")]),
      context: ActionContextSnapshot()
    )

    expectFalse(executed.didExecute)
    guard case .failed(let failure) = result else {
      Issue.record("Expected failed result")
      return
    }
    expectEqual(failure.diagnostic.actionID, "git.discard_selected")
    expectTrue(failure.message.contains("unexpected"))
    expectEqual(failure.diagnostic.recovery, .needsUserAction)
    expectEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
  }

  @Test
  func invalidPayloadWrongTypeThroughAliasUsesCanonicalDiagnosticAndKey() throws {
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [descriptor],
        deprecatedAliases: ["git.discard": "git.discard_selected"]
      ))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard", payload: ["target": .bool(false)]),
      context: ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failed result")
      return
    }
    expectEqual(failure.diagnostic.actionID, "git.discard_selected")
    expectTrue(failure.message.contains("target"))
    expectTrue(failure.message.contains("string"))
    expectEqual(failure.diagnostic.message, failure.message)
  }

  @Test
  func invalidPayloadMissingRequiredThroughAliasUsesCanonicalDiagnosticAndKey() throws {
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [descriptor],
        deprecatedAliases: ["git.discard": "git.discard_selected"]
      ))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard"),
      context: ActionContextSnapshot()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failed result")
      return
    }
    expectEqual(failure.diagnostic.actionID, "git.discard_selected")
    expectTrue(failure.message.contains("target"))
    expectEqual(failure.diagnostic.message, failure.message)
  }

  @Test
  func availabilityValidatesPayloadBeforeEvaluatingDescriptor() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "pane.close",
      payloadSchema: ActionPayloadSchema(fields: [
        "pane_id": ActionPayloadField(.string)
      ]),
      availability: { _, _ in
        executed.markExecuted()
        return .available
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let availability = dispatcher.availability(
      ActionRequest(id: "pane.close", payload: ["pane_id": .number(1)]),
      context: ActionContextSnapshot()
    )

    expectFalse(executed.didExecute)
    expectEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason:
            "Invalid payload for action: pane.close; expected string for payload key: pane_id",
          diagnosticCode: "invalid_payload"
        ))
    )
  }

  @Test
  func availabilityPassesCanonicalRequestToDescriptor() throws {
    let captured = RequestCapture()
    let descriptor = Self.descriptor(
      id: "pane.split_right",
      payloadSchema: ActionPayloadSchema(fields: [
        "pane_id": ActionPayloadField(.string)
      ]),
      availability: { request, _ in
        captured.capture(request)
        return .available
      }
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [descriptor],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      ))

    let availability = dispatcher.availability(
      ActionRequest(id: "pane.split_vertical", payload: ["pane_id": .string("pane-1")]),
      context: ActionContextSnapshot()
    )

    expectEqual(availability, .available)
    expectEqual(captured.request?.id, "pane.split_right")
    expectEqual(captured.request?.payload["pane_id"], .string("pane-1"))
  }

  @Test
  func canDispatchUsesRequestAwareAvailability() throws {
    let descriptor = Self.descriptor(
      id: "pane.close",
      payloadSchema: ActionPayloadSchema(fields: [
        "pane_id": ActionPayloadField(.string)
      ]),
      availability: { request, _ in
        request.payload["pane_id"] == .string("pane-1")
          ? .available
          : .unavailable(ActionUnavailable(reason: "Wrong pane.", diagnosticCode: "wrong_pane"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    expectTrue(
      dispatcher.canDispatch(
        ActionRequest(id: "pane.close", payload: ["pane_id": .string("pane-1")]),
        context: ActionContextSnapshot()
      )
    )
    expectFalse(
      dispatcher.canDispatch(
        ActionRequest(id: "pane.close", payload: ["pane_id": .string("pane-2")]),
        context: ActionContextSnapshot()
      )
    )
  }

  @Test
  func unavailableActionDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let unavailable = ActionUnavailable(
      reason: "No focused pane is available.",
      diagnosticCode: "missing_focused_pane"
    )
    let descriptor = Self.descriptor(
      id: "pane.close",
      availability: { _, _ in .unavailable(unavailable) },
      handler: { _, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.close"), context: ActionContextSnapshot())

    expectFalse(executed.didExecute)
    expectEqual(result, .unavailable(unavailable))
  }

  @Test
  func hiddenActionReturnsUnavailableAndDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let unavailable = ActionUnavailable(
      reason: "Hidden in this context.",
      diagnosticCode: "hidden_in_context"
    )
    let descriptor = Self.descriptor(
      id: "pane.reveal",
      availability: { _, _ in .hidden(unavailable) },
      handler: { _, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.reveal"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.reveal"), context: ActionContextSnapshot())

    expectFalse(executed.didExecute)
    expectEqual(result, .unavailable(unavailable))
  }

  @Test
  func confirmationRequiredActionDoesNotExecuteWithoutConfirmation() throws {
    let executed = ExecutionProbe()
    let prompt = ActionConfirmationPrompt(
      title: "Discard Changes",
      message: "Discard selected changes?",
      destructive: true
    )
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      requiresConfirmation: true,
      confirmationPrompt: prompt,
      handler: { _, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected"), context: ActionContextSnapshot())

    expectFalse(executed.didExecute)
    expectEqual(result, .requiresConfirmation(prompt))
  }

  @Test
  func confirmedActionExecutes() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      requiresConfirmation: true,
      confirmationPrompt: ActionConfirmationPrompt(
        title: "Discard Changes",
        message: "Discard selected changes?",
        destructive: true
      ),
      handler: { request, _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("test-confirmation")
    )

    expectTrue(executed.didExecute)
    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected")))
  }

  @Test
  func confirmedAliasActionExecutesWithCanonicalRequest() throws {
    let descriptor = Self.descriptor(id: "pane.split_right")
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [descriptor],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      ))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.split_vertical"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("test-confirmation")
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
  }

  @Test
  func fallbackConfirmationPromptIsDestructiveForConfigMutation() throws {
    let prompt = try Self.fallbackConfirmationPrompt(for: [.mutatesConfig])

    expectEqual(prompt.destructive, true)
  }

  @Test
  func fallbackConfirmationPromptIsDestructiveForSessionMutation() throws {
    let prompt = try Self.fallbackConfirmationPrompt(for: [.mutatesSession])

    expectEqual(prompt.destructive, true)
  }

  private static func fallbackConfirmationPrompt(for sideEffects: ActionSideEffects) throws
    -> ActionConfirmationPrompt
  {
    let descriptor = Self.descriptor(
      id: "settings.reset",
      sideEffects: sideEffects,
      requiresConfirmation: true
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "settings.reset"), context: ActionContextSnapshot())

    guard case .requiresConfirmation(let prompt) = result else {
      fatalError("Expected confirmation prompt")
    }
    return prompt
  }

  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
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
      confirmationPrompt: confirmationPrompt,
      recordsActivity: false,
      availability: availability,
      handler: handler
    )
  }
}

final class ExecutionProbe: @unchecked Sendable {
  private(set) var didExecute = false

  func markExecuted() {
    didExecute = true
  }
}

final class RequestCapture: @unchecked Sendable {
  private(set) var request: ActionRequest?

  func capture(_ request: ActionRequest) {
    self.request = request
  }
}
