import Foundation
import IbudoCommands
import IbudoCore
import Observation

public typealias SSHProfilesPanelAsyncActionDispatch =
  @MainActor @Sendable (
    ActionRequest,
    ActionContextSnapshot,
    ActionDispatchConfirmation
  ) async throws -> ActionDispatchResult

@MainActor
@Observable
public final class SSHProfilesRuntimeInvalidationState {
  public private(set) var revision = 0

  public init() {}

  public func invalidate() {
    revision &+= 1
  }
}

public struct SSHProfileTagChipPresentation: Equatable, Identifiable, Sendable {
  public let id: Int
  public let name: String
}

public struct SSHProfileTagsPresentation: Equatable, Sendable {
  public let visibleChips: [SSHProfileTagChipPresentation]
  public let overflowCount: Int
  public let accessibilityText: String

  public init(tags: [String]) {
    let boundedTags = Array(tags.prefix(SSHProfileLimits.maxTags))
    visibleChips = boundedTags.prefix(3).enumerated().map {
      SSHProfileTagChipPresentation(id: $0.offset, name: $0.element)
    }
    overflowCount = max(0, boundedTags.count - visibleChips.count)
    accessibilityText = "Tags: \(boundedTags.joined(separator: ", "))"
  }
}

public enum SSHProfilesPanelContent: Equatable, Sendable {
  case loading
  case refreshFailed(hasLastSafeRows: Bool)
  case empty
  case noResults
  case rows
}

public struct SSHProfilesPendingConfirmation: Equatable, Sendable {
  public let request: ActionRequest
  public let prompt: ActionConfirmationPrompt
  public let closesEditorOnSuccess: Bool

  public init(
    request: ActionRequest,
    prompt: ActionConfirmationPrompt,
    closesEditorOnSuccess: Bool
  ) {
    self.request = request
    self.prompt = prompt
    self.closesEditorOnSuccess = closesEditorOnSuccess
  }
}

public struct SSHInvalidProfileReview: Equatable, Sendable {
  public let profileID: UUID
  public let deletionToken: SSHInvalidProfileDeletionToken

  public init(profileID: UUID, deletionToken: SSHInvalidProfileDeletionToken) {
    self.profileID = profileID
    self.deletionToken = deletionToken
  }
}

@MainActor
@Observable
public final class SSHProfileActionPresentationState {
  public private(set) var request: SSHProfileActionPresentationRequest?

  public init() {}

  public func present(
    _ request: SSHProfileActionPresentationRequest
  ) -> SSHProfileActionEffectResult {
    self.request = request
    return .succeeded
  }

  public func clear() {
    request = nil
  }
}

@MainActor
@Observable
public final class SSHProfilesPanelState {
  public var query: String
  public var favoritesOnly: Bool
  public var selectedTags: Set<String>
  public var selectedProfileID: UUID?
  public var editor: SSHProfileEditorState?
  public var pendingConfirmation: SSHProfilesPendingConfirmation?
  public var failureMessage: String?
  public var failedRequest: ActionRequest?
  public private(set) var failedRequestNeedsConfirmation: Bool
  public var invalidProfileReview: SSHInvalidProfileReview?

  public init(
    query: String = "",
    favoritesOnly: Bool = false,
    selectedTags: Set<String> = [],
    selectedProfileID: UUID? = nil,
    editor: SSHProfileEditorState? = nil,
    pendingConfirmation: SSHProfilesPendingConfirmation? = nil,
    failureMessage: String? = nil,
    failedRequest: ActionRequest? = nil,
    invalidProfileReview: SSHInvalidProfileReview? = nil
  ) {
    self.query = query
    self.favoritesOnly = favoritesOnly
    self.selectedTags = selectedTags
    self.selectedProfileID = selectedProfileID
    self.editor = editor
    self.pendingConfirmation = pendingConfirmation
    self.failureMessage = failureMessage
    self.failedRequest = failedRequest
    failedRequestNeedsConfirmation = false
    self.invalidProfileReview = invalidProfileReview
  }

  public func clearFilters() {
    query = ""
    favoritesOnly = false
    selectedTags = []
  }

  public func dispatch(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    using dispatch:
      (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    finish(
      dispatch(request, context, .none),
      request: request,
      closesEditorOnSuccess: Self.isEditorSave(request.id)
    )
  }

  public func dispatchAsync(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    using dispatch: SSHProfilesPanelAsyncActionDispatch
  ) async throws {
    let result = try await dispatch(request, context, .none)
    try Task.checkCancellation()
    finish(
      result,
      request: request,
      closesEditorOnSuccess: Self.isEditorSave(request.id)
    )
  }

  public func confirmPending(
    context: ActionContextSnapshot,
    using dispatch:
      (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    guard let pendingConfirmation else { return }
    let result = dispatch(
      pendingConfirmation.request,
      context,
      .confirmed(pendingConfirmation.prompt.id)
    )
    self.pendingConfirmation = nil
    let reloadRequest = editor == nil ? nil : Self.reloadRequest(after: pendingConfirmation)
    finish(
      result,
      request: pendingConfirmation.request,
      closesEditorOnSuccess: pendingConfirmation.closesEditorOnSuccess
    )
    if case .failed = result,
      editor == nil,
      Self.isRetriableConfirmedMutation(pendingConfirmation)
    {
      failedRequest = pendingConfirmation.request
      failedRequestNeedsConfirmation = true
    }
    if case .succeeded = result, let reloadRequest {
      finish(
        dispatch(reloadRequest, context, .none),
        request: reloadRequest,
        closesEditorOnSuccess: false
      )
    }
  }

  public var confirmationActionTitle: String {
    guard let prompt = pendingConfirmation?.prompt else { return "Confirm" }
    if Self.isConflict(prompt) { return "Reload latest" }
    return prompt.destructive ? "Delete" : "Confirm"
  }

  public func retryFailure(
    context: ActionContextSnapshot,
    using dispatch:
      (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  ) {
    guard let failedRequest else { return }
    let needsConfirmation = failedRequestNeedsConfirmation
    let result = dispatch(failedRequest, context, .none)
    finish(
      result,
      request: failedRequest,
      closesEditorOnSuccess: false
    )
    if case .requiresConfirmation = result, needsConfirmation {
      self.failedRequest = failedRequest
      failedRequestNeedsConfirmation = true
    }
  }

  public func dismissFailure() {
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
  }

  public func cancelConfirmation() {
    pendingConfirmation = nil
  }

  public func cancelEditor() {
    editor = nil
    pendingConfirmation = nil
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
  }

  public func present(
    _ request: SSHProfileActionPresentationRequest,
    matching profile: SSHProfile?
  ) {
    pendingConfirmation = nil
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
    switch request {
    case .create:
      editor = SSHProfileEditorState(operation: .create, form: SSHProfileEditorForm())
      invalidProfileReview = nil
    case .edit(let profileID, let expectedRevision, let draft):
      let provenance = profile?.id == profileID ? profile?.sourceProvenance : nil
      editor = SSHProfileEditorState(
        operation: .edit(
          profileID: profileID,
          expectedRevision: expectedRevision,
          sourceProvenance: provenance
        ),
        draft: draft
      )
      invalidProfileReview = nil
    case .recovery(let intent):
      editor = SSHProfileEditorState(
        operation: .recovery(
          profileID: intent.profileID,
          token: intent.token,
          fieldMarkers: intent.values.fieldMarkers,
          sourceProvenance: intent.sourceProvenance
        ),
        form: SSHProfileEditorForm(recoveryValues: intent.values)
      )
      invalidProfileReview = nil
    case .deleteOrReimport(let profileID, let invalidRowToken):
      editor = nil
      invalidProfileReview = SSHInvalidProfileReview(
        profileID: profileID,
        deletionToken: invalidRowToken
      )
    }
  }

  private func finish(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    closesEditorOnSuccess: Bool
  ) {
    switch result {
    case .succeeded:
      failureMessage = nil
      failedRequest = nil
      failedRequestNeedsConfirmation = false
      editor?.failureMessage = nil
      if closesEditorOnSuccess { editor = nil }
    case .requiresConfirmation(let prompt):
      failedRequest = nil
      failedRequestNeedsConfirmation = false
      pendingConfirmation = SSHProfilesPendingConfirmation(
        request: request,
        prompt: prompt,
        closesEditorOnSuccess: closesEditorOnSuccess && prompt.title != "SSH profile changed"
      )
    case .failed(let failure):
      failureMessage = failure.message
      editor?.failureMessage = failure.message
      failedRequest = editor == nil && failure.diagnostic.recovery == .retryable ? request : nil
      failedRequestNeedsConfirmation = false
    case .unavailable(let unavailable):
      failureMessage = unavailable.reason
      editor?.failureMessage = unavailable.reason
      failedRequest = nil
      failedRequestNeedsConfirmation = false
    }
  }

  private static func isEditorSave(_ actionID: ActionID) -> Bool {
    ["ssh.create_profile", "ssh.update_profile", "ssh.recover_profile"].contains(
      actionID.rawValue)
  }

  private static func reloadRequest(
    after pending: SSHProfilesPendingConfirmation
  ) -> ActionRequest? {
    guard isConflict(pending.prompt),
      case .string(let rawProfileID)? = pending.request.payload["profile_id"],
      UUID(uuidString: rawProfileID) != nil
    else { return nil }
    return ActionRequest(
      id: "ssh.edit_profile",
      payload: ["profile_id": .string(rawProfileID)]
    )
  }

  private static func isConflict(_ prompt: ActionConfirmationPrompt) -> Bool {
    prompt.title == "SSH profile changed"
  }

  private static func isRetriableConfirmedMutation(
    _ pending: SSHProfilesPendingConfirmation
  ) -> Bool {
    !isConflict(pending.prompt)
      && ["ssh.delete_profile", "ssh.duplicate_profile"].contains(pending.request.id.rawValue)
  }
}

@MainActor
public struct SSHProfilesPanelModel: Equatable {
  public let snapshot: SSHProfilesRuntimeSnapshot
  public let projection: SSHProfilesPanelProjection?
  public let query: String
  public let filter: SSHProfilePanelFilter

  public init(
    snapshot: SSHProfilesRuntimeSnapshot,
    projection: SSHProfilesPanelProjection?,
    state: SSHProfilesPanelState
  ) {
    self.snapshot = snapshot
    self.projection = projection
    self.query = state.query
    self.filter = SSHProfilePanelFilter(
      favoritesOnly: state.favoritesOnly,
      selectedTags: state.selectedTags
    )
  }

  public var filteredProjection: SSHProfilesPanelProjection? {
    guard let projection else { return nil }
    let filteredProfiles = SSHProfilesPanelProjection.filteredAndOrderedProfiles(
      projection.validRows.map(\.profile),
      query: query,
      filter: filter
    )
    let rowsByID = Dictionary(
      uniqueKeysWithValues: projection.validRows.map {
        ($0.profile.id, $0)
      })
    let includesInvalidRows =
      query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !filter.favoritesOnly && filter.selectedTags.isEmpty
    return SSHProfilesPanelProjection(
      validRows: filteredProfiles.compactMap { rowsByID[$0.id] },
      invalidRows: includesInvalidRows ? projection.invalidRows : []
    )
  }

  public var content: SSHProfilesPanelContent {
    switch snapshot {
    case .initialLoading:
      return .loading
    case .refreshFailed:
      return .refreshFailed(hasLastSafeRows: hasFilteredRows)
    case .loaded:
      guard let projection else { return .empty }
      guard !projection.validRows.isEmpty || !projection.invalidRows.isEmpty else {
        return .empty
      }
      return hasFilteredRows ? .rows : .noResults
    }
  }

  public var availableTags: [String] {
    Array(Set(projection?.validRows.flatMap(\.profile.tags) ?? []))
      .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  private var hasFilteredRows: Bool {
    guard let filteredProjection else { return false }
    return !filteredProjection.validRows.isEmpty || !filteredProjection.invalidRows.isEmpty
  }
}

public struct SSHSidebarEntrypoint: Equatable, Sendable {
  public init() {}

  public func toggle(dispatch: (ActionRequest) -> ActionDispatchResult) {
    _ = dispatch(ActionRequest(id: "workspace_tab.toggle_ssh_sidebar"))
  }
}
