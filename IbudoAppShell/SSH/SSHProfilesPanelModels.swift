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

struct SSHProfilesCapturedConfirmation: Sendable {
  let pending: SSHProfilesPendingConfirmation
  let presentationGeneration: Int
}

public struct SSHCredentialSavePendingConfirmation: Equatable, Sendable {
  public let snapshot: SSHCredentialSaveAuthorizationSnapshot
  public let prompt: ActionConfirmationPrompt
  public let submission: SSHProfileEditorState.Submission

  public init(
    snapshot: SSHCredentialSaveAuthorizationSnapshot,
    prompt: ActionConfirmationPrompt,
    submission: SSHProfileEditorState.Submission
  ) {
    self.snapshot = snapshot
    self.prompt = prompt
    self.submission = submission
  }
}

public struct SSHCredentialProfileRowDeleteAction: Equatable, Sendable {
  public let title: String
  public let request: ActionRequest
}

public struct SSHCredentialProfileRowPresentation: Equatable, Sendable {
  public let deleteActions: [SSHCredentialProfileRowDeleteAction]

  public init(profile: SSHProfile) {
    let purposes = Set(profile.credentialLinks.map(\.purpose))
    deleteActions = SSHCredentialPurpose.allCases.compactMap { purpose in
      guard purposes.contains(purpose) else { return nil }
      return SSHCredentialProfileRowDeleteAction(
        title: purpose.deleteActionTitle,
        request: SSHProfilesPanelActionRequests.deleteCredential(profile, purpose: purpose))
    }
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
  public var editor: SSHProfileEditorState? {
    didSet {
      guard oldValue !== editor else { return }
      presentationGeneration &+= 1
      oldValue?.configureFormChangeInvalidation({})
      invalidateCredentialSaveAuthorization()
      bindEditorFormInvalidation()
    }
  }
  public var pendingConfirmation: SSHProfilesPendingConfirmation?
  public var pendingCredentialSaveConfirmation: SSHCredentialSavePendingConfirmation?
  public private(set) var credentialCoordinationResult: SSHCredentialCoordinationResult?
  public private(set) var credentialResultMessage: String?
  public var failureMessage: String?
  public var failedRequest: ActionRequest?
  public private(set) var failedRequestNeedsConfirmation: Bool
  public var invalidProfileReview: SSHInvalidProfileReview?
  public private(set) var mutationPending = false
  @ObservationIgnored private var credentialSaveAuthorizationInvalidation: @MainActor () -> Void
  @ObservationIgnored private var presentationGeneration = 0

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
    pendingCredentialSaveConfirmation = nil
    credentialCoordinationResult = nil
    credentialResultMessage = nil
    self.failureMessage = failureMessage
    self.failedRequest = failedRequest
    failedRequestNeedsConfirmation = false
    self.invalidProfileReview = invalidProfileReview
    credentialSaveAuthorizationInvalidation = {}
    bindEditorFormInvalidation()
  }

  public func configureCredentialSaveAuthorizationInvalidation(
    _ invalidate: @escaping @MainActor () -> Void
  ) {
    credentialSaveAuthorizationInvalidation = invalidate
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
    presentationGeneration &+= 1
    clearCredentialResultPresentation()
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
    guard !mutationPending else { return }
    mutationPending = true
    defer { mutationPending = false }
    presentationGeneration &+= 1
    let initiatingGeneration = presentationGeneration
    clearCredentialResultPresentation()
    let captured = try await SSHCredentialCoordinationDispatchCapture.capture {
      try await dispatch(request, context, .none)
    }
    try Task.checkCancellation()
    guard initiatingGeneration == presentationGeneration else { return }
    finish(
      captured.value,
      request: request,
      closesEditorOnSuccess: Self.isEditorSave(request.id)
    )
    presentCapturedCoordination(captured.coordinationResult)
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

  public func confirmPendingAsync(
    context: ActionContextSnapshot,
    using dispatch: SSHProfilesPanelAsyncActionDispatch
  ) async throws {
    guard let captured = capturePendingConfirmationForAsyncDispatch() else { return }
    try await confirmCapturedAsync(captured, context: context, using: dispatch)
  }

  func capturePendingConfirmationForAsyncDispatch() -> SSHProfilesCapturedConfirmation? {
    guard !mutationPending, let pendingConfirmation else { return nil }
    self.pendingConfirmation = nil
    mutationPending = true
    return SSHProfilesCapturedConfirmation(
      pending: pendingConfirmation,
      presentationGeneration: presentationGeneration)
  }

  func confirmCapturedAsync(
    _ confirmation: SSHProfilesCapturedConfirmation,
    context: ActionContextSnapshot,
    using dispatch: SSHProfilesPanelAsyncActionDispatch
  ) async throws {
    guard mutationPending else { return }
    defer { mutationPending = false }
    let capturedResult = try await SSHCredentialCoordinationDispatchCapture.capture {
      try await dispatch(
        confirmation.pending.request,
        context,
        .confirmed(confirmation.pending.prompt.id))
    }
    try Task.checkCancellation()
    guard confirmation.presentationGeneration == presentationGeneration else { return }
    let reloadRequest = editor == nil ? nil : Self.reloadRequest(after: confirmation.pending)
    finish(
      capturedResult.value,
      request: confirmation.pending.request,
      closesEditorOnSuccess: confirmation.pending.closesEditorOnSuccess)
    if case .failed = capturedResult.value,
      editor == nil,
      capturedResult.coordinationResult?.profileLinksCommitted != true,
      Self.isRetriableConfirmedMutation(confirmation.pending)
    {
      failedRequest = confirmation.pending.request
      failedRequestNeedsConfirmation = true
    }
    presentCapturedCoordination(capturedResult.coordinationResult)
    if case .succeeded = capturedResult.value, let reloadRequest {
      let result = try await dispatch(reloadRequest, context, .none)
      guard confirmation.presentationGeneration == presentationGeneration else { return }
      finish(result, request: reloadRequest, closesEditorOnSuccess: false)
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

  public func retryFailureAsync(
    context: ActionContextSnapshot,
    using dispatch: SSHProfilesPanelAsyncActionDispatch
  ) async throws {
    guard !mutationPending, let request = failedRequest else { return }
    let needsConfirmation = failedRequestNeedsConfirmation
    try await dispatchAsync(request, context: context, using: dispatch)
    if pendingConfirmation != nil, needsConfirmation {
      failedRequest = request
      failedRequestNeedsConfirmation = true
    }
  }

  public func dismissFailure() {
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
  }

  public func cancelConfirmation() {
    guard pendingConfirmation != nil else { return }
    pendingConfirmation = nil
    presentationGeneration &+= 1
  }

  public func cancelEditor() {
    guard canCancelEditor else { return }
    closeEditor()
  }

  public func invalidatePresentation() {
    presentationGeneration &+= 1
    closeEditor()
    invalidProfileReview = nil
    selectedProfileID = nil
    clearCredentialResultPresentation()
  }

  public func dismissEditor() {
    guard !isEditorInteractiveDismissDisabled else { return }
    closeEditor()
  }

  public var canCancelEditor: Bool { !mutationPending }

  public var isEditorInteractiveDismissDisabled: Bool { mutationPending }

  public func cancelCredentialSaveConfirmation() {
    invalidateCredentialSaveAuthorization()
  }

  private func closeEditor() {
    let invalidatesThroughEditorChange = editor != nil
    editor?.clearCredentialDrafts()
    editor = nil
    if !invalidatesThroughEditorChange {
      invalidateCredentialSaveAuthorization()
    }
    pendingConfirmation = nil
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
  }

  public func present(
    _ request: SSHProfileActionPresentationRequest,
    matching profile: SSHProfile?,
    configuredCredentials: [SSHCredentialPurpose: SSHCredentialPresentation] = [:],
    allowsCredentials: Bool = true
  ) {
    clearCredentialResultPresentation()
    pendingConfirmation = nil
    failureMessage = nil
    failedRequest = nil
    failedRequestNeedsConfirmation = false
    switch request {
    case .create:
      editor = SSHProfileEditorState(
        operation: .create, form: SSHProfileEditorForm(), allowsCredentials: allowsCredentials)
      invalidProfileReview = nil
    case .edit(let profileID, let expectedRevision, let draft):
      let provenance = profile?.id == profileID ? profile?.sourceProvenance : nil
      editor = SSHProfileEditorState(
        operation: .edit(
          profileID: profileID,
          expectedRevision: expectedRevision,
          sourceProvenance: provenance
        ),
        draft: draft,
        configuredCredentials: configuredCredentials,
        administratorUsesLogin: profile?.credentialLinks.administratorUsesLogin ?? false,
        allowsCredentials: allowsCredentials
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

  @discardableResult
  public func presentLoadingConfiguredCredentials(
    _ request: SSHProfileActionPresentationRequest,
    matching profile: SSHProfile?,
    load: (UUID) async throws -> [SSHCredentialPurpose: SSHCredentialPresentation]
  ) async -> Bool {
    switch request {
    case .edit(let profileID, let expectedRevision, _):
      guard profile?.id == profileID,
        profile?.profileRevision == expectedRevision.rawValue
      else {
        failureMessage = "The SSH profile changed. Try editing it again."
        failedRequest = nil
        failedRequestNeedsConfirmation = false
        return false
      }
      do {
        let configured = try await load(profileID)
        guard !Task.isCancelled else { return false }
        present(request, matching: profile, configuredCredentials: configured)
        return true
      } catch {
        guard !Task.isCancelled else { return false }
        failureMessage = "Saved credential status could not be loaded."
        failedRequest = nil
        failedRequestNeedsConfirmation = false
        return false
      }
    case .create, .recovery, .deleteOrReimport:
      present(request, matching: profile)
      return true
    }
  }

  public func requireCredentialSaveConfirmation(
    snapshot: SSHCredentialSaveAuthorizationSnapshot,
    prompt: ActionConfirmationPrompt,
    submission: SSHProfileEditorState.Submission
  ) {
    guard editor?.submission == submission, !mutationPending else { return }
    pendingCredentialSaveConfirmation = SSHCredentialSavePendingConfirmation(
      snapshot: snapshot,
      prompt: prompt,
      submission: submission)
  }

  public func presentCredentialCoordination(_ result: SSHCredentialCoordinationResult) {
    editor?.consumeCredentialResult(result)
    recordCredentialCoordinationPresentation(result)
  }

  private func recordCredentialCoordinationPresentation(_ result: SSHCredentialCoordinationResult) {
    credentialCoordinationResult = result
    credentialResultMessage = Self.credentialResultMessage(result)
    guard result.outcome != .saved, result.outcome != .preserved else { return }
    let message = Self.credentialMessage(result)
    failureMessage = message
    editor?.failureMessage = message
  }

  private func presentCapturedCoordination(_ result: SSHCredentialCoordinationResult?) {
    guard let result else { return }
    presentCredentialCoordination(result)
    guard result.profileLinksCommitted else { return }
    failedRequest = nil
    failedRequestNeedsConfirmation = false
  }

  public func performCredentialSave(
    _ request: SSHProfileEditorCredentialSaveRequest,
    submission: SSHProfileEditorState.Submission,
    using coordinate:
      @escaping @MainActor @Sendable (
        SSHProfileEditorCredentialSaveRequest
      ) async -> SSHProfileEditorCredentialSaveResult
  ) async {
    guard !mutationPending, let initiatingEditor = editor,
      initiatingEditor.submission == submission
    else { return }
    let submittedDraft = initiatingEditor.saveDraftSnapshot()
    clearCredentialResultPresentation()
    mutationPending = true
    defer { mutationPending = false }
    let saveResult = await coordinate(request)
    guard !Task.isCancelled else { return }
    guard editor === initiatingEditor else { return }
    let result = saveResult.coordinationResult
    if result.profileLinksCommitted {
      let hasNewerChanges = initiatingEditor.hasDraftChanges(since: submittedDraft)
      guard let authoritativeProfile = saveResult.authoritativeProfile else {
        editor?.rejectCommittedCredentialSaveRetry(result)
        recordCredentialCoordinationPresentation(result)
        let message = "The saved profile could not be reloaded safely."
        failureMessage = message
        editor?.failureMessage = message
        return
      }
      do {
        try initiatingEditor.rebaseCommittedCredentialSave(
          result,
          profile: authoritativeProfile,
          submitted: submittedDraft)
      } catch {
        editor?.rejectCommittedCredentialSaveRetry(result)
        let message = "The saved profile could not be reloaded safely."
        failureMessage = message
        editor?.failureMessage = message
        recordCredentialCoordinationPresentation(result)
        return
      }
      recordCredentialCoordinationPresentation(result)
      guard !hasNewerChanges, result.outcome == .saved || result.outcome == .preserved else {
        return
      }
      closeEditor()
      return
    }
    presentCredentialCoordination(result)
  }

  private func invalidateCredentialSaveAuthorization() {
    pendingCredentialSaveConfirmation = nil
    credentialSaveAuthorizationInvalidation()
  }

  private func clearCredentialResultPresentation() {
    credentialCoordinationResult = nil
    credentialResultMessage = nil
  }

  private func bindEditorFormInvalidation() {
    guard let editor else { return }
    editor.configureFormChangeInvalidation { [weak self, weak editor] in
      guard let self, self.editor === editor else { return }
      self.invalidateCredentialSaveAuthorization()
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

  private static func credentialMessage(_ result: SSHCredentialCoordinationResult) -> String {
    if let message = committedPurposeCleanupFailureMessage(result) { return message }
    return switch result.outcome {
    case .staleProfile: "SSH profile changed."
    case .keychainCleanupFailed:
      "The profile changed, but saved credential cleanup could not finish."
    case .cancelled: "Saved credential operation was cancelled."
    case .authenticationDenied: "System authentication was denied."
    case .keychainLocked: "The Keychain is unavailable."
    case .itemMissing: "The saved credential is missing."
    case .profileSaveFailed: "The SSH profile could not be changed."
    case .failed: "SSH credential operation failed."
    case .saved, .preserved: ""
    }
  }

  private static func credentialResultMessage(
    _ result: SSHCredentialCoordinationResult
  ) -> String? {
    if let message = committedPurposeCleanupFailureMessage(result) { return message }
    switch result.outcome {
    case .saved, .preserved:
      return nil
    case .keychainCleanupFailed where result.profileLinksCommitted:
      return "Saved credential changes applied, but cleanup could not finish"
    case .cancelled: return "Saved credential operation cancelled"
    case .authenticationDenied: return "System authentication denied"
    case .keychainLocked: return "Keychain unavailable"
    case .itemMissing: return "Saved credential missing"
    case .staleProfile: return "SSH profile changed"
    case .profileSaveFailed: return "The SSH profile could not be changed"
    case .keychainCleanupFailed, .failed: return "SSH credential operation failed"
    }
  }

  private static func committedPurposeCleanupFailureMessage(
    _ result: SSHCredentialCoordinationResult
  ) -> String? {
    guard result.outcome == .keychainCleanupFailed,
      result.profileLinksCommitted,
      result.cleanupOutcome == .keychainCleanupFailed,
      result.touchedPurposes.count == 1,
      result.purposeOutcomes.count == 1,
      let purpose = result.touchedPurposes.first,
      let purposeOutcome = result.purposeOutcomes.first,
      purposeOutcome.purpose == purpose
    else { return nil }
    let field = credentialFieldName(purpose)
    switch purposeOutcome.outcome {
    case .cancelled:
      return
        "The \(field) was removed from the profile, but Keychain cleanup was cancelled and remains unfinished."
    case .authenticationDenied:
      return
        "The \(field) was removed from the profile, but system authentication was denied and Keychain cleanup remains unfinished."
    case .keychainLocked:
      return
        "The \(field) was removed from the profile, but the Keychain is locked or unavailable and cleanup remains unfinished."
    case .keychainCleanupFailed, .failed:
      return
        "The \(field) was removed from the profile, but Keychain cleanup failed and remains unfinished."
    case .saved, .preserved, .itemMissing, .staleProfile, .profileSaveFailed:
      return nil
    }
  }

  private static func credentialFieldName(_ purpose: SSHCredentialPurpose) -> String {
    switch purpose {
    case .loginPassword: "login password"
    case .privateKeyPassphrase: "key passphrase"
    case .administratorPassword: "administrator password"
    }
  }
}

extension Array where Element == SSHProfileCredentialLink {
  fileprivate var administratorUsesLogin: Bool {
    guard
      let login = first(where: { $0.purpose == .loginPassword }),
      let administrator = first(where: { $0.purpose == .administratorPassword })
    else { return false }
    return login.credentialID == administrator.credentialID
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

extension SSHCredentialCoordinationResult {
  public static func failedWithoutProfileMutation() -> Self {
    try! Self(
      outcome: .failed,
      profileLinksCommitted: false,
      touchedPurposes: [],
      purposeOutcomes: [])
  }
}

extension SSHProfileEditorCredentialSaveResult {
  public static func failedWithoutProfileMutation() -> Self {
    Self(
      coordinationResult: .failedWithoutProfileMutation(),
      authoritativeProfile: nil)
  }
}
