import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import Observation

/// Owns the presentation snapshot and the original receipt of any uncertain write.
@MainActor @Observable
final class ServerSnippetsRuntime {
  static var retryDelayForTesting: Duration?
  let service: any ServerSnippetsServing
  private let recover: @Sendable (ServerSnippetOperation) async throws -> Bool
  private var pending: (operation: ServerSnippetOperation, request: ActionRequest)?
  private var identity: ServerIdentity?
  var hasPendingMutation: Bool { pending != nil }
  private var isMutating = false
  private var generation = 0
  @ObservationIgnored private var observation: Task<Void, Never>?
  private var observationSuspended = false
  private(set) var snippets: [Snippet] = []
  private(set) var loadState: SnippetsPanelLoadState = .loading
  var didChange: (@MainActor () -> Void)?

  init(
    service: any ServerSnippetsServing,
    recover: @escaping @Sendable (ServerSnippetOperation) async throws -> Bool = { _ in
      throw ServerServiceError.invalidResponse
    }
  ) {
    self.service = service
    self.recover = recover
  }

  deinit { observation?.cancel() }

  func stopObserving(preservingSnapshot: Bool = false) {
    observationSuspended = true
    generation += 1
    observation?.cancel()
    observation = nil
    guard !preservingSnapshot else { return }
    clearSnapshot()
    loadState = .loading
  }

  func refresh() {
    observationSuspended = false
    generation += 1
    let generation = generation
    observation?.cancel()
    if identity == nil {
      loadState = .loading
      didChange?()
    }
    observation = Task { [weak self, service] in
      var backoff = RetryBackoff()
      while !Task.isCancelled {
        do {
          let result = try await service.listSnippets()
          backoff.reset()
          guard self?.apply(result, generation: generation) == true else { return }
          var cursor = result.cursor
          while !Task.isCancelled {
            let next = try await service.waitForChanges(after: cursor)
            guard self?.generation == generation else { return }
            guard next.identity == cursor.identity else { throw ServerServiceError.staleIdentity }
            if next != cursor { break }
            cursor = next
          }
        } catch {
          guard let self, self.generation == generation, !Task.isCancelled else { return }
          if case ServerServiceError.staleIdentity = error { self.clearSnapshot() }
          if self.identity == nil {
            self.loadState = .failed("Could not load snippets. Reconnecting to the server…")
            self.didChange?()
          }
          do { try await Task.sleep(for: Self.retryDelayForTesting ?? backoff.nextDelay()) } catch { return }
        }
      }
    }
  }

  private func clearSnapshot() {
    identity = nil
    snippets = []
  }

  private func apply(_ result: ServerServiceResult<[Snippet]>, generation: Int) -> Bool {
    guard self.generation == generation, !Task.isCancelled else { return false }
    identity = result.cursor.identity
    snippets = result.value
    loadState = .idle
    didChange?()
    return true
  }

  func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation,
    currentTerminalTarget: @MainActor (PaneContentID) -> TerminalContextTarget? = { _ in nil },
    effects: @escaping @MainActor (Snippet?) -> SnippetActionHandlers
  ) async -> ActionDispatchResult {
    let mutation = ["snippet.create", "snippet.update", "snippet.delete"].contains(
      request.id.rawValue)
    if mutation {
      guard !isMutating else { return failure(request, "A snippet change is in progress.") }
      isMutating = true
    }
    defer { if mutation { isMutating = false } }
    do {
      if mutation, let pending {
        // Recovery only checks the original receipt. A second submission never replays it.
        let succeeded: Bool
        do {
          succeeded = try await recover(pending.operation)
        } catch let error as ServerServiceError where Self.receiptIsSettledOrGone(error) {
          // A receipt dies with the server run that issued it and expires after ten
          // minutes. Holding a dead one would refuse every later snippet change.
          self.pending = nil
          refreshAfterMutation()
          return failure(
            request,
            "The previous snippet change could not be confirmed. Check the list before saving again."
          )
        }
        self.pending = nil
        refreshAfterMutation()
        if pending.request == request {
          return succeeded ? .succeeded(ActionDispatchReceipt(actionID: request.id)) : missing()
        }
        return failure(
          request, "The previous snippet change finished. Refresh before saving again.")
      }
      try Task.checkCancellation()
      switch request.id.rawValue {
      case "snippet.create", "snippet.update":
        guard case .string(let title) = request.payload["title"],
          case .string(let body) = request.payload["body"]
        else { return failure(request, "Snippet draft is invalid.") }
        let draft = try SnippetDraft(title: title, body: body).normalized()
        let result: ServerServiceResult<Snippet?>
        if request.id == "snippet.create" {
          result = try await service.create(id: SnippetID(UUID().uuidString), draft: draft)
        } else {
          guard let id = snippetID(request) else { return failure(request, "Missing snippet ID.") }
          result = try await service.update(id: id, draft: draft)
        }
        guard result.value != nil else {
          refreshAfterMutation()
          return missing()
        }
        refreshAfterMutation()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      case "snippet.delete":
        guard confirmation == .confirmed(SnippetActionHandlers.deleteConfirmationID) else {
          return failure(request, "Snippet delete confirmation is invalid.")
        }
        guard let id = snippetID(request) else { return failure(request, "Missing snippet ID.") }
        guard try await service.delete(id: id).value else {
          refreshAfterMutation()
          return missing()
        }
        refreshAfterMutation()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      default:
        guard let id = snippetID(request) else { return failure(request, "Missing snippet ID.") }
        let capturedIdentity = identity
        let result = try await service.snippet(id: id)
        try Task.checkCancellation()
        guard capturedIdentity == identity, result.cursor.identity == capturedIdentity else {
          return failure(request, "The snippet server changed. Refresh and try again.")
        }
        guard let snippet = result.value else {
          refreshAfterMutation()
          return missing()
        }
        if request.id == "snippet.paste", !context.composerFocused {
          guard
            let original = context.commandDeliveryTargetPane?.resolvedTerminalContext?
              .contextTarget,
            currentTerminalTarget(original.paneContentID) == original
          else {
            return failure(request, "The original terminal session changed. Try pasting again.")
          }
        }
        let handlers = effects(snippet)
        switch request.id.rawValue {
        case "snippet.paste": return handlers.paste(request, context, confirmation)
        case "snippet.copy": return handlers.copy(request, context, confirmation)
        case "snippet.edit": return handlers.edit(request, context, confirmation)
        default: return failure(request, "Snippet action is unavailable.")
        }
      }
    } catch ServerSnippetMutationError.unconfirmed(let operation) {
      // A recovery failure still belongs to the original request, even if the draft changed.
      if pending == nil { pending = (operation, request) }
      return failure(
        request, "The snippet change was not confirmed. Try again to check it.")
    } catch {
      let hasDraft = request.id == "snippet.create" || request.id == "snippet.update"
      return failure(
        request, "The snippet server is unavailable." + (hasDraft ? " Your draft has been kept." : ""))
    }
  }

  private func refreshAfterMutation() {
    if !observationSuspended { refresh() }
  }

  private static func receiptIsSettledOrGone(_ error: ServerServiceError) -> Bool {
    switch error {
    case .staleIdentity, .remote: true
    default: false
    }
  }

  private func snippetID(_ request: ActionRequest) -> SnippetID? {
    guard case .string(let id) = request.payload["snippet_id"] else { return nil }
    return SnippetID(id)
  }

  private func missing() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "Snippet is no longer available.", diagnosticCode: "missing_snippet"))
  }

  private func failure(_ request: ActionRequest, _ message: String) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: request.id, domain: .system, severity: .error, recovery: .needsUserAction,
          message: message, diagnosticCode: "snippet_server_failed")))
  }
}
