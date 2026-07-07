import Foundation
import IbudoCore

public struct TmuxSelectSessionRequest: Equatable, Sendable {
  public let tmuxSessionID: String
  public let paneID: PaneContentID

  public init(tmuxSessionID: String, paneID: PaneContentID) {
    self.tmuxSessionID = tmuxSessionID
    self.paneID = paneID
  }
}

public struct TmuxSelectWindowRequest: Equatable, Sendable {
  public let tmuxWindowID: String
  public let paneID: PaneContentID

  public init(tmuxWindowID: String, paneID: PaneContentID) {
    self.tmuxWindowID = tmuxWindowID
    self.paneID = paneID
  }
}

public struct TmuxSelectPaneRequest: Equatable, Sendable {
  public let tmuxPaneID: String
  public let paneID: PaneContentID

  public init(tmuxPaneID: String, paneID: PaneContentID) {
    self.tmuxPaneID = tmuxPaneID
    self.paneID = paneID
  }
}

public struct TmuxActionHandlers: Sendable {
  public let selectSessionAvailability: ActionAvailabilityEvaluator
  public let selectSession: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectWindowAvailability: ActionAvailabilityEvaluator
  public let selectWindow: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let selectPaneAvailability: ActionAvailabilityEvaluator
  public let selectPane: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    selectSession:
      @escaping @Sendable (TmuxSelectSessionRequest, ActionContextSnapshot) -> ActionDispatchResult,
    selectWindow:
      @escaping @Sendable (TmuxSelectWindowRequest, ActionContextSnapshot) -> ActionDispatchResult,
    selectPane:
      @escaping @Sendable (TmuxSelectPaneRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) {
    self.selectSessionAvailability = availability
    self.selectSession = { request, context in
      do {
        return selectSession(
          try Self.selectSessionRequest(from: request, context: context), context)
      } catch let error as TmuxActionPayloadError {
        return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
      } catch {
        return .failed(
          Self.failure(request.id, "Tmux action payload is invalid.", "invalid_payload"))
      }
    }

    self.selectWindowAvailability = availability
    self.selectWindow = { request, context in
      do {
        return selectWindow(try Self.selectWindowRequest(from: request, context: context), context)
      } catch let error as TmuxActionPayloadError {
        return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
      } catch {
        return .failed(
          Self.failure(request.id, "Tmux action payload is invalid.", "invalid_payload"))
      }
    }

    self.selectPaneAvailability = availability
    self.selectPane = { request, context in
      do {
        return selectPane(try Self.selectPaneRequest(from: request, context: context), context)
      } catch let error as TmuxActionPayloadError {
        return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
      } catch {
        return .failed(
          Self.failure(request.id, "Tmux action payload is invalid.", "invalid_payload"))
      }
    }
  }

  public static let unavailable = TmuxActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    selectSession: { _, _ in .unavailable(unavailableRuntime()) },
    selectWindow: { _, _ in .unavailable(unavailableRuntime()) },
    selectPane: { _, _ in .unavailable(unavailableRuntime()) }
  )

  public static func descriptors(actions: TmuxActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "tool.tmux.select_session",
        title: "Switch Tmux Session",
        payloadSchema: ActionPayloadSchema(fields: [
          "tmux_session_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
        availability: actions.selectSessionAvailability,
        handler: { request, context, _ in actions.selectSession(request, context) }
      ),
      descriptor(
        id: "tool.tmux.select_window",
        title: "Switch Tmux Window",
        payloadSchema: ActionPayloadSchema(fields: [
          "tmux_window_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
        availability: actions.selectWindowAvailability,
        handler: { request, context, _ in actions.selectWindow(request, context) }
      ),
      descriptor(
        id: "tool.tmux.select_pane",
        title: "Switch Tmux Pane",
        payloadSchema: ActionPayloadSchema(fields: [
          "tmux_pane_id": ActionPayloadField(.string),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
        availability: actions.selectPaneAvailability,
        handler: { request, context, _ in actions.selectPane(request, context) }
      ),
    ]
  }

  private static func descriptor(
    id: ActionID,
    title: String,
    payloadSchema: ActionPayloadSchema,
    availability: @escaping ActionAvailabilityEvaluator,
    handler: @escaping ActionHandler
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: .terminal,
      context: .terminalPane,
      payloadSchema: payloadSchema,
      sideEffects: [.mutatesExternalState],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: availability,
      handler: handler
    )
  }

  private static func selectSessionRequest(
    from request: ActionRequest,
    context: ActionContextSnapshot
  ) throws -> TmuxSelectSessionRequest {
    let target = try resolvedPaneContext(
      from: request,
      context: context,
      capability: .selectSession
    )
    return TmuxSelectSessionRequest(
      tmuxSessionID: try tmuxID("tmux_session_id", prefix: "$", from: request),
      paneID: target.paneID
    )
  }

  private static func selectWindowRequest(
    from request: ActionRequest,
    context: ActionContextSnapshot
  ) throws -> TmuxSelectWindowRequest {
    let target = try resolvedPaneContext(
      from: request,
      context: context,
      capability: .selectWindow
    )
    return TmuxSelectWindowRequest(
      tmuxWindowID: try tmuxID("tmux_window_id", prefix: "@", from: request),
      paneID: target.paneID
    )
  }

  private static func selectPaneRequest(
    from request: ActionRequest,
    context: ActionContextSnapshot
  ) throws -> TmuxSelectPaneRequest {
    let target = try resolvedPaneContext(
      from: request,
      context: context,
      capability: .selectPane
    )
    return TmuxSelectPaneRequest(
      tmuxPaneID: try tmuxID("tmux_pane_id", prefix: "%", from: request),
      paneID: target.paneID
    )
  }

  private static func tmuxID(
    _ key: String,
    prefix: Character,
    from request: ActionRequest
  ) throws -> String {
    guard case .string(let value) = request.payload[key],
      value.first == prefix,
      value.dropFirst().allSatisfy(\.isNumber),
      !value.dropFirst().isEmpty
    else {
      throw TmuxActionPayloadError.invalidTmuxID(key)
    }
    return value
  }

  private static func resolvedPaneContext(
    from request: ActionRequest,
    context: ActionContextSnapshot,
    capability: TmuxTerminalContextSwitchCapability
  ) throws -> TmuxResolvedPaneContext {
    let target: TmuxResolvedPaneContext
    if let requestedPaneID = try optionalPaneID(from: request) {
      if let deliveryTargetPane = context.commandDeliveryTargetPane,
        deliveryTargetPane.id == requestedPaneID
      {
        target = try validate(deliveryTargetPane)
      } else if let lastTerminalLikePane = context.lastTerminalLikePane,
        lastTerminalLikePane.id == requestedPaneID
      {
        target = try validate(lastTerminalLikePane)
      } else {
        throw TmuxActionPayloadError.invalidContext
      }
    } else {
      target = try defaultPaneContext(from: context)
    }

    try validate(target.tmux, capability: capability)
    return target
  }

  private static func optionalPaneID(from request: ActionRequest) throws -> PaneContentID? {
    guard let payload = request.payload["pane_id"] else {
      return nil
    }

    guard case .string(let value) = payload, !value.isEmpty else {
      throw TmuxActionPayloadError.invalidContext
    }

    return PaneContentID(value)
  }

  private static func defaultPaneContext(from context: ActionContextSnapshot) throws
    -> TmuxResolvedPaneContext
  {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind == .terminal
    {
      return try validate(deliveryTargetPane)
    }

    if let lastTerminalLikePane = context.lastTerminalLikePane {
      return try validate(lastTerminalLikePane)
    }

    if context.commandDeliveryTargetPane?.kind == .sshTerminal {
      throw TmuxActionPayloadError.unsupportedPaneKind
    }

    throw TmuxActionPayloadError.invalidContext
  }

  private static func validate(_ pane: PaneActionContext) throws -> TmuxResolvedPaneContext {
    switch pane.kind {
    case .terminal:
      guard let resolved = pane.resolvedTerminalContext, resolved.paneContentID == pane.id else {
        throw TmuxActionPayloadError.invalidContext
      }
      guard resolved.paneKind == .terminal else {
        throw TmuxActionPayloadError.unsupportedPaneKind
      }
      return TmuxResolvedPaneContext(paneID: pane.id, tmux: resolved.tmux)
    case .sshTerminal:
      throw TmuxActionPayloadError.unsupportedPaneKind
    case .browser, .filePreview, .changes, .capturedPanel:
      throw TmuxActionPayloadError.invalidContext
    }
  }

  private static func validate(_ pane: TerminalLikeActionContext) throws -> TmuxResolvedPaneContext
  {
    guard let resolved = pane.resolvedTerminalContext, resolved.paneContentID == pane.id else {
      throw TmuxActionPayloadError.invalidContext
    }
    guard resolved.paneKind == .terminal else {
      throw TmuxActionPayloadError.unsupportedPaneKind
    }
    return TmuxResolvedPaneContext(paneID: pane.id, tmux: resolved.tmux)
  }

  private static func validate(
    _ tmux: TmuxTerminalContextProviderSnapshot,
    capability: TmuxTerminalContextSwitchCapability
  ) throws {
    guard tmux.status == .available else {
      throw tmux.status == .stale ? TmuxActionPayloadError.staleContext : .invalidContext
    }

    guard tmux.tmuxCapabilities.contains(capability) else {
      throw TmuxActionPayloadError.invalidContext
    }
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Tmux runtime is not available.",
      diagnosticCode: TmuxTerminalContextDiagnosticCode.missing.rawValue
    )
  }

  private static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private struct TmuxResolvedPaneContext: Equatable, Sendable {
  let paneID: PaneContentID
  let tmux: TmuxTerminalContextProviderSnapshot
}

private enum TmuxActionPayloadError: Error {
  case invalidTmuxID(String)
  case invalidContext
  case staleContext
  case unsupportedPaneKind

  var message: String {
    switch self {
    case .invalidTmuxID(let key):
      "Tmux \(key) is invalid."
    case .invalidContext:
      "Tmux action context is invalid."
    case .staleContext:
      "Tmux action context is stale."
    case .unsupportedPaneKind:
      "Tmux actions require a local terminal pane."
    }
  }

  var diagnosticCode: String {
    switch self {
    case .invalidTmuxID(let key):
      "invalid_\(key)"
    case .invalidContext:
      TmuxTerminalContextDiagnosticCode.invalidContext.rawValue
    case .staleContext:
      TmuxTerminalContextDiagnosticCode.staleContext.rawValue
    case .unsupportedPaneKind:
      TmuxTerminalContextDiagnosticCode.unsupportedPaneKind.rawValue
    }
  }
}
