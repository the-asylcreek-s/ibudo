import Foundation
import IbudoCore

public enum SnippetPasteResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct SnippetActionHandlers: Sendable {
  public var asyncHandler: AsyncActionHandler?

  public static let deleteConfirmationID = "delete-snippet"

  public let pasteAvailability: ActionAvailabilityEvaluator
  public let paste: ActionHandler
  public let copyAvailability: ActionAvailabilityEvaluator
  public let copy: ActionHandler
  public var createAvailability: ActionAvailabilityEvaluator
  public let create: ActionHandler
  public let openCreateModalAvailability: ActionAvailabilityEvaluator
  public let openCreateModal: ActionHandler
  public let editAvailability: ActionAvailabilityEvaluator
  public let edit: ActionHandler
  public var updateAvailability: ActionAvailabilityEvaluator
  public let update: ActionHandler
  public var deleteAvailability: ActionAvailabilityEvaluator
  public let delete: ActionHandler

  public init(
    snippet: @escaping @Sendable (SnippetID) throws -> Snippet?,
    create: @escaping @Sendable (SnippetDraft) throws -> Snippet,
    openCreateModal: @escaping @Sendable () throws -> Void = {},
    edit: @escaping @Sendable (SnippetID) throws -> Void,
    update: @escaping @Sendable (SnippetID, SnippetDraft) throws -> Snippet?,
    delete: @escaping @Sendable (SnippetID) throws -> Bool,
    copyBody: @escaping @Sendable (String) throws -> Void,
    pasteIntoComposer:
      @escaping @Sendable (ActionContextSnapshot, String) ->
      SnippetPasteResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Composer paste is not available.",
            diagnosticCode: "missing_composer_runtime"
          ))
      },
    pasteSnippet: @escaping @Sendable (PaneContentID, String) -> SnippetPasteResult
  ) {
    pasteAvailability = { request, context in
      if context.composerFocused {
        guard context.workspaceTab != nil else {
          return .unavailable(Self.missingComposerTarget())
        }
        return Self.snippetAvailability(request: request, snippet: snippet)
      }
      guard Self.terminalLikePane(in: context) != nil else {
        return .unavailable(Self.missingTerminalLikeTarget())
      }
      return Self.snippetAvailability(request: request, snippet: snippet)
    }
    paste = { request, context, _ in
      if context.composerFocused {
        guard context.workspaceTab != nil else {
          return .unavailable(Self.missingComposerTarget())
        }
        return Self.withSnippet(request: request, snippet: snippet) { value in
          Self.dispatchResult(
            requestID: request.id,
            from: pasteIntoComposer(context, value.body)
          )
        }
      }
      guard let pane = Self.terminalLikePane(in: context) else {
        return .unavailable(Self.missingTerminalLikeTarget())
      }
      return Self.withSnippet(request: request, snippet: snippet) { value in
        Self.dispatchResult(requestID: request.id, from: pasteSnippet(pane.id, value.body))
      }
    }

    copyAvailability = { request, _ in
      Self.snippetAvailability(request: request, snippet: snippet)
    }
    copy = { request, _, _ in
      Self.withSnippet(request: request, snippet: snippet) { value in
        do {
          try copyBody(value.body)
          return Self.succeeded(request.id)
        } catch {
          return .failed(Self.failure(request.id, "Snippet copy failed.", "snippet_copy_failed"))
        }
      }
    }

    createAvailability = { _, _ in .available }
    self.create = { request, _, _ in
      do {
        let draft = try Self.draft(from: request)
        _ = try create(draft)
        return Self.succeeded(request.id)
      } catch is SnippetValidationError {
        return .failed(
          Self.failure(request.id, "Snippet draft is invalid.", "snippet_validation_failed"))
      } catch {
        return .failed(
          Self.failure(request.id, "Snippet storage failed.", "snippet_storage_failed"))
      }
    }

    openCreateModalAvailability = { _, _ in .available }
    self.openCreateModal = { request, _, _ in
      do {
        try openCreateModal()
        return Self.succeeded(request.id)
      } catch {
        return .failed(
          Self.failure(request.id, "Snippet editor failed.", "snippet_editor_failed"))
      }
    }

    editAvailability = { request, _ in
      Self.snippetAvailability(request: request, snippet: snippet)
    }
    self.edit = { request, _, _ in
      return Self.withSnippetID(request: request) { id in
        do {
          guard try snippet(id) != nil else {
            return .unavailable(Self.missingSnippet())
          }
          try edit(id)
          return Self.succeeded(request.id)
        } catch {
          return .failed(
            Self.failure(request.id, "Snippet storage failed.", "snippet_storage_failed"))
        }
      }
    }

    updateAvailability = { request, _ in
      Self.snippetAvailability(request: request, snippet: snippet)
    }
    self.update = { request, _, _ in
      return Self.withSnippetID(request: request) { id in
        do {
          let draft = try Self.draft(from: request)
          guard try update(id, draft) != nil else {
            return .unavailable(Self.missingSnippet())
          }
          return Self.succeeded(request.id)
        } catch is SnippetValidationError {
          return .failed(
            Self.failure(request.id, "Snippet draft is invalid.", "snippet_validation_failed"))
        } catch {
          return .failed(
            Self.failure(request.id, "Snippet storage failed.", "snippet_storage_failed"))
        }
      }
    }

    deleteAvailability = { request, _ in
      Self.snippetAvailability(request: request, snippet: snippet)
    }
    self.delete = { request, _, confirmation in
      guard confirmation == .confirmed(Self.deleteConfirmationID) else {
        return .failed(
          Self.failure(
            request.id,
            "Snippet delete confirmation is invalid.",
            "invalid_snippet_delete_confirmation"
          ))
      }
      return Self.withSnippetID(request: request) { id in
        do {
          guard try delete(id) else {
            return .unavailable(Self.missingSnippet())
          }
          return Self.succeeded(request.id)
        } catch {
          return .failed(
            Self.failure(request.id, "Snippet storage failed.", "snippet_storage_failed"))
        }
      }
    }
  }

  public static let unavailable = SnippetActionHandlers(
    pasteAvailability: unavailableAvailability,
    paste: unavailableHandler,
    copyAvailability: unavailableAvailability,
    copy: unavailableHandler,
    createAvailability: unavailableAvailability,
    create: unavailableHandler,
    openCreateModalAvailability: unavailableAvailability,
    openCreateModal: unavailableHandler,
    editAvailability: unavailableAvailability,
    edit: unavailableHandler,
    updateAvailability: unavailableAvailability,
    update: unavailableHandler,
    deleteAvailability: unavailableAvailability,
    delete: unavailableHandler
  )

  private init(
    pasteAvailability: @escaping ActionAvailabilityEvaluator,
    paste: @escaping ActionHandler,
    copyAvailability: @escaping ActionAvailabilityEvaluator,
    copy: @escaping ActionHandler,
    createAvailability: @escaping ActionAvailabilityEvaluator,
    create: @escaping ActionHandler,
    openCreateModalAvailability: @escaping ActionAvailabilityEvaluator,
    openCreateModal: @escaping ActionHandler,
    editAvailability: @escaping ActionAvailabilityEvaluator,
    edit: @escaping ActionHandler,
    updateAvailability: @escaping ActionAvailabilityEvaluator,
    update: @escaping ActionHandler,
    deleteAvailability: @escaping ActionAvailabilityEvaluator,
    delete: @escaping ActionHandler
  ) {
    self.pasteAvailability = pasteAvailability
    self.paste = paste
    self.copyAvailability = copyAvailability
    self.copy = copy
    self.createAvailability = createAvailability
    self.create = create
    self.openCreateModalAvailability = openCreateModalAvailability
    self.openCreateModal = openCreateModal
    self.editAvailability = editAvailability
    self.edit = edit
    self.updateAvailability = updateAvailability
    self.update = update
    self.deleteAvailability = deleteAvailability
    self.delete = delete
  }

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { _, _ in
    .unavailable(unavailableRuntime())
  }

  private static let unavailableHandler: ActionHandler = { _, _, _ in
    .unavailable(unavailableRuntime())
  }

  private static func snippetAvailability(
    request: ActionRequest,
    snippet: @escaping @Sendable (SnippetID) throws -> Snippet?
  ) -> ActionAvailability {
    guard case .string(let rawID) = request.payload["snippet_id"] else {
      return .unavailable(
        ActionUnavailable(reason: "Missing snippet ID.", diagnosticCode: "invalid_payload")
      )
    }

    do {
      return try snippet(SnippetID(rawID)) == nil ? .unavailable(missingSnippet()) : .available
    } catch {
      return .available
    }
  }

  private static func withSnippet(
    request: ActionRequest,
    snippet: @escaping @Sendable (SnippetID) throws -> Snippet?,
    _ body: (Snippet) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    withSnippetID(request: request) { id in
      do {
        guard let value = try snippet(id) else {
          return .unavailable(missingSnippet())
        }
        return body(value)
      } catch {
        return .failed(failure(request.id, "Snippet storage failed.", "snippet_storage_failed"))
      }
    }
  }

  private static func withSnippetID(
    request: ActionRequest,
    _ body: (SnippetID) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    guard case .string(let rawID) = request.payload["snippet_id"] else {
      return .failed(failure(request.id, "Missing snippet ID.", "invalid_payload"))
    }
    return body(SnippetID(rawID))
  }

  private static func draft(from request: ActionRequest) throws -> SnippetDraft {
    guard case .string(let title) = request.payload["title"],
      case .string(let body) = request.payload["body"]
    else {
      throw SnippetActionHandlerError.invalidPayload
    }
    return try SnippetDraft(title: title, body: body).normalized()
  }

  private static func terminalLikePane(in context: ActionContextSnapshot) -> PaneActionContext? {
    guard let pane = context.commandDeliveryTargetPane, pane.kind.isTerminalLike else {
      return nil
    }
    return pane
  }

  private static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func dispatchResult(
    requestID: ActionID,
    from result: SnippetPasteResult
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      return succeeded(requestID)
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

  private static func missingComposerTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Snippet paste requires the focused composer tab.",
      diagnosticCode: "missing_composer_target"
    )
  }

  private static func missingTerminalLikeTarget() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Snippet paste requires a terminal-like target pane.",
      diagnosticCode: "missing_terminal_like_target"
    )
  }

  private static func missingSnippet() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Snippet is no longer available.",
      diagnosticCode: "missing_snippet"
    )
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Snippet runtime is not available.",
      diagnosticCode: "missing_snippet_runtime"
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
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private enum SnippetActionHandlerError: Error {
  case invalidPayload
  case unavailable
}
