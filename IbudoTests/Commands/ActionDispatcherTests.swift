import IbudoCore
import XCTest

@testable import IbudoCommands

final class ActionDispatcherTests: XCTestCase {
  func testUnknownActionReturnsFailure() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: []))

    let result = dispatcher.dispatch(
      ActionRequest(id: "missing.action"), context: ActionContextSnapshot())

    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.message, "Unknown action: missing.action")
    XCTAssertEqual(failure.diagnostic.domain, .system)
    XCTAssertEqual(failure.diagnostic.severity, .error)
    XCTAssertEqual(failure.diagnostic.recovery, .needsUserAction)
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "unknown_action")
  }

  func testInvalidPayloadUnknownKeyDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["unexpected": .string("selection")]),
      context: ActionContextSnapshot()
    )

    XCTAssertFalse(executed.didExecute)
    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.diagnostic.actionID, "git.discard_selected")
    XCTAssertTrue(failure.message.contains("unexpected"))
    XCTAssertEqual(failure.diagnostic.recovery, .needsUserAction)
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
  }

  func testInvalidPayloadWrongTypeThroughAliasUsesCanonicalDiagnosticAndKey() throws {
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
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.diagnostic.actionID, "git.discard_selected")
    XCTAssertTrue(failure.message.contains("target"))
    XCTAssertTrue(failure.message.contains("string"))
    XCTAssertEqual(failure.diagnostic.message, failure.message)
  }

  func testInvalidPayloadMissingRequiredThroughAliasUsesCanonicalDiagnosticAndKey() throws {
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
      return XCTFail("Expected failed result")
    }
    XCTAssertEqual(failure.diagnostic.actionID, "git.discard_selected")
    XCTAssertTrue(failure.message.contains("target"))
    XCTAssertEqual(failure.diagnostic.message, failure.message)
  }

  func testUnavailableActionDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let unavailable = ActionUnavailable(
      reason: "No focused pane is available.",
      diagnosticCode: "missing_focused_pane"
    )
    let descriptor = Self.descriptor(
      id: "pane.close",
      availability: { _ in .unavailable(unavailable) },
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.close"), context: ActionContextSnapshot())

    XCTAssertFalse(executed.didExecute)
    XCTAssertEqual(result, .unavailable(unavailable))
  }

  func testHiddenActionReturnsUnavailableAndDoesNotExecuteHandler() throws {
    let executed = ExecutionProbe()
    let unavailable = ActionUnavailable(
      reason: "Hidden in this context.",
      diagnosticCode: "hidden_in_context"
    )
    let descriptor = Self.descriptor(
      id: "pane.reveal",
      availability: { _ in .hidden(unavailable) },
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.reveal"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.reveal"), context: ActionContextSnapshot())

    XCTAssertFalse(executed.didExecute)
    XCTAssertEqual(result, .unavailable(unavailable))
  }

  func testConfirmationRequiredActionDoesNotExecuteWithoutConfirmation() throws {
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
      handler: { _, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected"), context: ActionContextSnapshot())

    XCTAssertFalse(executed.didExecute)
    XCTAssertEqual(result, .requiresConfirmation(prompt))
  }

  func testConfirmedActionExecutes() throws {
    let executed = ExecutionProbe()
    let descriptor = Self.descriptor(
      id: "git.discard_selected",
      requiresConfirmation: true,
      confirmationPrompt: ActionConfirmationPrompt(
        title: "Discard Changes",
        message: "Discard selected changes?",
        destructive: true
      ),
      handler: { request, _ in
        executed.markExecuted()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry(descriptors: [descriptor]))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed
    )

    XCTAssertTrue(executed.didExecute)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.discard_selected")))
  }

  func testConfirmedAliasActionExecutesWithCanonicalRequest() throws {
    let descriptor = Self.descriptor(id: "pane.split_right")
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(
        descriptors: [descriptor],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      ))

    let result = dispatcher.dispatch(
      ActionRequest(id: "pane.split_vertical"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
  }

  func testFallbackConfirmationPromptIsDestructiveForConfigMutation() throws {
    let prompt = try Self.fallbackConfirmationPrompt(for: [.mutatesConfig])

    XCTAssertEqual(prompt.destructive, true)
  }

  func testFallbackConfirmationPromptIsDestructiveForSessionMutation() throws {
    let prompt = try Self.fallbackConfirmationPrompt(for: [.mutatesSession])

    XCTAssertEqual(prompt.destructive, true)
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
    availability: @escaping ActionAvailabilityEvaluator = { _ in .available },
    handler: @escaping ActionHandler = { request, _ in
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
