import IbudoCommands
import IbudoCore
import Testing

struct InputSendKeyActionSwiftPMTests {
  @Test
  func descriptorRegistersInputSendKeyWithRequiredKeyPayload() throws {
    let registry = try ActionRegistry.builtIns(inputActions: Self.handlers())
    let descriptor = try #require(registry.descriptor(for: "input.send_key"))

    expectEqual(descriptor.category, .system)
    expectEqual(descriptor.context, .workspace)
    expectEqual(
      descriptor.payloadSchema.fields,
      ["key": ActionPayloadField(.string)]
    )
    expectTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    expectFalse(descriptor.requiresConfirmation)
    expectFalse(descriptor.recordsActivity)
  }

  @Test
  func dispatcherRejectsMissingNonStringAndInvalidKeyBeforeDelivery() throws {
    let recorder = Recorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(inputActions: Self.handlers(recorder: recorder))
    )
    let context = ActionContextSnapshot()

    let missing = dispatcher.dispatch(ActionRequest(id: "input.send_key"), context: context)
    let nonString = dispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .bool(true)]),
      context: context
    )
    let invalid = dispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("ctrl-")]),
      context: context
    )

    Self.expectInvalidPayload(missing)
    Self.expectInvalidPayload(nonString)
    Self.expectUnavailable(invalid, code: "input_key_invalid")
    expectTrue(recorder.requests.isEmpty)
  }

  @Test
  func availabilityRejectsInvalidStringDestinationKey() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(inputActions: Self.handlers())
    )

    let availability = dispatcher.availability(
      ActionRequest(id: "input.send_key", payload: ["key": .string("ctrl-")]),
      context: ActionContextSnapshot()
    )

    expectEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Input key is invalid.",
          diagnosticCode: "input_key_invalid"
        ))
    )
  }

  @Test
  func dispatcherInvokesInjectedDeliveryForValidPayload() throws {
    let recorder = Recorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(inputActions: Self.handlers(recorder: recorder))
    )
    let context = ActionContextSnapshot(
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("CTRL-L")]),
      context: context
    )

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: "input.send_key")))
    expectEqual(recorder.requests.map(\.key.normalized), ["ctrl-l"])
    expectEqual(recorder.contexts.map(\.keyboardOwnerPane?.id.rawValue), ["pane-1"])
  }

  @Test
  func dispatcherReturnsUnavailableWhenDeliveryHasNoSupportedContext() throws {
    let recorder = Recorder(
      result: .unavailable(
        ActionUnavailable(
          reason: "No focused context can receive key input.",
          diagnosticCode: "input_key_context_unavailable"
        ))
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(inputActions: Self.handlers(recorder: recorder))
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "input.send_key", payload: ["key": .string("up")]),
      context: ActionContextSnapshot()
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No focused context can receive key input.",
          diagnosticCode: "input_key_context_unavailable"
        ))
    )
    expectEqual(recorder.requests.map(\.key.normalized), ["up"])
  }

  @Test
  func rootSearchExcludesInputSendKeyBecauseRequiredPayloadIsAbsent() throws {
    let registry = try ActionRegistry.builtIns(inputActions: Self.handlers())
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])

    let rows = source.rows(
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(),
        activeContexts: [.workspace],
        paletteOpen: false
      ))

    expectNotNil(registry.descriptor(for: "input.send_key"))
    expectFalse(Set(rows.compactMap(\.actionID).map(\.rawValue)).contains("input.send_key"))
  }

  private static func handlers(recorder: Recorder = Recorder()) -> InputSendKeyActionHandlers {
    InputSendKeyActionHandlers(sendKey: recorder.sendKey)
  }

  private static func expectInvalidPayload(_ result: ActionDispatchResult) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected invalid payload failure")
      return
    }
    expectEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
  }

  private static func expectUnavailable(_ result: ActionDispatchResult, code: String) {
    guard case .unavailable(let unavailable) = result else {
      Issue.record("Expected unavailable result")
      return
    }
    expectEqual(unavailable.diagnosticCode, code)
  }

  private final class Recorder: @unchecked Sendable {
    var requests: [InputSendKeyRequest] = []
    var contexts: [ActionContextSnapshot] = []
    let result: ActionDispatchResult

    init(result: ActionDispatchResult = .succeeded(ActionDispatchReceipt(actionID: "input.send_key"))) {
      self.result = result
    }

    func sendKey(
      _ request: InputSendKeyRequest,
      _ context: ActionContextSnapshot
    ) -> ActionDispatchResult {
      requests.append(request)
      contexts.append(context)
      return result
    }
  }
}
