import Foundation
import IbudoCore

public struct NvimOpenFileRequest: Equatable, Sendable {
  public let path: String
  public let mode: NvimOpenFileMode
  public let paneID: String?

  public init(path: String, mode: NvimOpenFileMode, paneID: String?) {
    self.path = path
    self.mode = mode
    self.paneID = paneID
  }
}

public struct NvimOpenInIbudoRequest: Equatable, Sendable {
  public let path: String
  public let sourceLabel: String?

  public init(path: String, sourceLabel: String?) {
    self.path = path
    self.sourceLabel = sourceLabel
  }
}

public struct NvimActionHandlers: Sendable {
  public let addComment: @Sendable (NvimAddCommentRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openFileAvailability: ActionAvailabilityEvaluator
  public let openFile: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openFileAsync: AsyncActionHandler?
  public let openFileInIbudoAvailability: ActionAvailabilityEvaluator
  public let openFileInIbudo:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openFile: @escaping @Sendable (NvimOpenFileRequest) -> ActionDispatchResult,
    openFileInIbudo: @escaping @Sendable (NvimOpenInIbudoRequest) -> ActionDispatchResult
  ) {
    self.init(
      availability: availability,
      openFile: { request, _ in openFile(request) },
      openFileInIbudo: { request, _ in openFileInIbudo(request) }
    )
  }

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openFile:
      @escaping @Sendable (NvimOpenFileRequest, ActionContextSnapshot) ->
      ActionDispatchResult,
    openFileInIbudo:
      @escaping @Sendable (NvimOpenInIbudoRequest, ActionContextSnapshot) ->
      ActionDispatchResult
  ) {
    self.init(
      openFileAvailability: availability,
      openFile: openFile,
      openFileInIbudoAvailability: availability,
      openFileInIbudo: openFileInIbudo
    )
  }

  public init(
    openFileAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openFile:
      @escaping @Sendable (NvimOpenFileRequest, ActionContextSnapshot) ->
      ActionDispatchResult,
    openFileAsync:
      (@Sendable (NvimOpenFileRequest, ActionContextSnapshot) async -> ActionDispatchResult)? = nil,
    openFileInIbudoAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    openFileInIbudo:
      @escaping @Sendable (NvimOpenInIbudoRequest, ActionContextSnapshot) ->
      ActionDispatchResult,
    addComment: @escaping @Sendable (NvimAddCommentRequest, ActionContextSnapshot) -> ActionDispatchResult = { _, _ in
      .unavailable(ActionUnavailable(reason: "Nvim comments unavailable.", diagnosticCode: "nvim_instance_missing"))
    }
  ) {
    self.addComment = addComment
    self.openFileAvailability = openFileAvailability
    self.openFile = { request, context in
      do {
        return openFile(try Self.openFileRequest(from: request), context)
      } catch let error as NvimActionPayloadError {
        return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
      } catch {
        return .failed(
          Self.failure(request.id, "Nvim action payload is invalid.", "invalid_payload"))
      }
    }
    self.openFileAsync = openFileAsync.map { asyncOpenFile in
      { @MainActor @Sendable request, context, _, _ in
        do {
          return await asyncOpenFile(try Self.openFileRequest(from: request), context)
        } catch let error as NvimActionPayloadError {
          return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
        } catch {
          return .failed(
            Self.failure(request.id, "Nvim action payload is invalid.", "invalid_payload"))
        }
      }
    }
    self.openFileInIbudoAvailability = openFileInIbudoAvailability
    self.openFileInIbudo = { request, context in
      do {
        return openFileInIbudo(try Self.openInIbudoRequest(from: request), context)
      } catch let error as NvimActionPayloadError {
        return .failed(Self.failure(request.id, error.message, error.diagnosticCode))
      } catch {
        return .failed(
          Self.failure(request.id, "Nvim action payload is invalid.", "invalid_payload"))
      }
    }
  }

  public static let unavailable = NvimActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    openFile: { _ in .unavailable(unavailableRuntime()) },
    openFileInIbudo: { _ in .unavailable(unavailableRuntime()) }
  )

  public static func descriptors(actions: NvimActionHandlers) -> [ActionDescriptor] {
    [
      ActionDescriptor(
        id: "tool.nvim.open_file",
        title: "Open File in nvim",
        category: .terminal,
        context: .terminalPane,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string),
          "mode": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
        sideEffects: [.mutatesExternalState],
        requiresConfirmation: false,
        recordsActivity: false,
        availability: actions.openFileAvailability,
        asyncHandler: actions.openFileAsync,
        handler: { request, context, _ in actions.openFile(request, context) }
      ),
      ActionDescriptor(
        id: "tool.nvim.open_file_in_ibudo",
        title: "Open File in Ibudo",
        category: .filePreview,
        context: .terminalPane,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string),
          "source_label": ActionPayloadField(.string, required: false),
        ]),
        sideEffects: [.mutatesSession],
        requiresConfirmation: false,
        recordsActivity: false,
        availability: actions.openFileInIbudoAvailability,
        handler: { request, context, _ in actions.openFileInIbudo(request, context) }
      ),
    ] + [commentDescriptor(actions: actions)]
  }

  private static func openFileRequest(from request: ActionRequest) throws -> NvimOpenFileRequest {
    let path = try normalizedPath(from: request)
    let mode = try openMode(from: request)
    let paneID = try optionalPaneID(from: request)
    return NvimOpenFileRequest(path: path, mode: mode, paneID: paneID)
  }

  private static func openInIbudoRequest(from request: ActionRequest) throws
    -> NvimOpenInIbudoRequest
  {
    NvimOpenInIbudoRequest(
      path: try normalizedPath(from: request),
      sourceLabel: optionalString("source_label", from: request)
    )
  }

  private static func normalizedPath(from request: ActionRequest) throws -> String {
    guard case .string(let path) = request.payload["path"] else {
      throw NvimActionPayloadError.invalidPath
    }
    do {
      return try LocalFileLocation(path: path).path
    } catch {
      throw NvimActionPayloadError.invalidPath
    }
  }

  private static func openMode(from request: ActionRequest) throws -> NvimOpenFileMode {
    guard let payload = request.payload["mode"] else {
      return .currentWindow
    }
    guard case .string(let rawMode) = payload, let mode = NvimOpenFileMode(rawValue: rawMode)
    else {
      throw NvimActionPayloadError.invalidMode
    }
    return mode
  }

  private static func optionalString(_ key: String, from request: ActionRequest) -> String? {
    guard let payload = request.payload[key] else {
      return nil
    }
    guard case .string(let value) = payload else {
      return nil
    }
    guard !value.isEmpty else {
      return nil
    }
    return value
  }

  private static func optionalPaneID(from request: ActionRequest) throws -> String? {
    guard let payload = request.payload["pane_id"] else {
      return nil
    }
    guard case .string(let value) = payload else {
      throw NvimActionPayloadError.invalidPaneID
    }
    guard !value.isEmpty else {
      return nil
    }
    return value
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Nvim runtime is not available.",
      diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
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

private enum NvimActionPayloadError: Error {
  case invalidMode
  case invalidPath
  case invalidPaneID

  var message: String {
    switch self {
    case .invalidMode:
      "Nvim open mode is invalid."
    case .invalidPath:
      "Nvim file path is invalid."
    case .invalidPaneID:
      "Nvim pane ID is invalid."
    }
  }

  var diagnosticCode: String {
    switch self {
    case .invalidMode:
      "invalid_nvim_open_mode"
    case .invalidPath:
      "invalid_nvim_path"
    case .invalidPaneID:
      "invalid_nvim_pane_id"
    }
  }
}
