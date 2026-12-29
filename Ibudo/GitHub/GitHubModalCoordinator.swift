import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

enum GitHubModalOutcome: Equatable, Sendable {
  case succeeded
  case cancelled
  case invalidated
}

struct GitHubCreateModalRequest: Sendable {
  let targetID: String
  let formID: String
  let context: ActionContextSnapshot
  let presentation: GitHubCreatePullRequestFormPresentation
  let isLoading: Bool
  let didPresent: @MainActor @Sendable () -> Void
  let revalidate:
    @MainActor @Sendable (
      GitHubCreatePullRequestFormValue
    ) async -> GitHubCreatePullRequestFormValidation
  let searchMetadata:
    @MainActor @Sendable (GitHubCreateMetadataField, String) async throws
      -> [GitHubCreateMetadataOption]

  init(
    targetID: String, formID: String, context: ActionContextSnapshot,
    presentation: GitHubCreatePullRequestFormPresentation,
    isLoading: Bool = false,
    didPresent: @escaping @MainActor @Sendable () -> Void = {},
    revalidate:
      @escaping @MainActor @Sendable (
        GitHubCreatePullRequestFormValue
      ) async -> GitHubCreatePullRequestFormValidation = { _ in
        GitHubCreatePullRequestFormValidation(
          consequenceTitle: "Create PR", selectionIsValid: true)
      },
    searchMetadata:
      @escaping @MainActor @Sendable (GitHubCreateMetadataField, String) async throws
      -> [GitHubCreateMetadataOption] = { _, _ in [] }
  ) {
    self.targetID = targetID
    self.formID = formID
    self.context = context
    self.presentation = presentation
    self.isLoading = isLoading
    self.didPresent = didPresent
    self.revalidate = revalidate
    self.searchMetadata = searchMetadata
  }
}

struct GitHubMergeModalRequest: Sendable {
  let targetID: String
  let formID: String
  let context: ActionContextSnapshot
  let presentation: GitHubMergePullRequestFormPresentation
  let isLoading: Bool
  let didPresent: @MainActor @Sendable () -> Void

  init(
    targetID: String, formID: String, context: ActionContextSnapshot,
    presentation: GitHubMergePullRequestFormPresentation,
    isLoading: Bool = false,
    didPresent: @escaping @MainActor @Sendable () -> Void = {}
  ) {
    self.targetID = targetID
    self.formID = formID
    self.context = context
    self.presentation = presentation
    self.isLoading = isLoading
    self.didPresent = didPresent
  }
}

struct GitHubConfirmationModalRequest: Sendable {
  let actionID: ActionID
  let targetID: String
  let context: ActionContextSnapshot
  let prompt: ActionConfirmationPrompt
}

typealias GitHubModalDispatch =
  @MainActor @Sendable (
    ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
  ) async -> ActionDispatchResult
typealias GitHubModalSubmissionScheduler =
  @MainActor (
    @escaping @MainActor @Sendable () async -> Void
  ) -> Void

@MainActor
final class GitHubModalCoordinator: NSObject {
  private enum Mode { case create, merge, confirmation }

  private let dispatch: GitHubModalDispatch
  private let isValid: @MainActor (String, ActionContextSnapshot) -> Bool
  private let scheduleSubmission: GitHubModalSubmissionScheduler
  private var mode: Mode?
  private var targetID: String?
  private var context: ActionContextSnapshot?
  private var continuation: CheckedContinuation<GitHubModalOutcome, Never>?
  private(set) weak var sheetParentWindow: NSWindow?
  private var clearsPresentationReferencesOnCompletion = false
  private var origin: GitPanelFocusOrigin?
  private var applicationUpdateObserver: NSObjectProtocol?
  private var createValidationTask: Task<Void, Never>?
  private var createValidationGeneration = 0
  private var createSelectionIsValid = false
  private var createCanSubmit = false
  var submissionIsTerminal = false
  private var retainsCreateValueOnTerminalCancel = false
  private var createLoadFailed = false
  private var createRequest: GitHubCreateModalRequest?
  var mergeDidDismiss: (() -> Void)?
  var mergeRequest: GitHubMergeModalRequest?
  private var confirmationRequest: GitHubConfirmationModalRequest?

  var windowForTesting: NSPanel?
  static var beginSheetForTesting: (@MainActor (NSWindow, NSPanel) -> Void)?
  static var endSheetForTesting: (@MainActor (NSWindow, NSPanel) -> Void)?
  var createStateForTesting: GitHubCreatePullRequestFormState?
  var mergeStateForTesting: GitHubMergePullRequestFormState?
  var confirmationStateForTesting: GitHubPullRequestConfirmationFormState?
  var createFormValues: [String: GitHubCreatePullRequestFormValue] = [:]
  var retainedCreateValues: [String: GitHubCreatePullRequestFormValue] = [:]
  var mergeFormValues: [String: GitHubMergePullRequestFormValue] = [:]
  var lifecycleEventsForTesting: [String] = []

  init(
    dispatch: @escaping GitHubModalDispatch,
    isValid: @escaping @MainActor (String, ActionContextSnapshot) -> Bool = { _, _ in true },
    scheduleSubmission: @escaping GitHubModalSubmissionScheduler = { submission in
      Task { @MainActor in await submission() }
    }
  ) {
    self.dispatch = dispatch
    self.isValid = isValid
    self.scheduleSubmission = scheduleSubmission
  }

  func presentCreate(
    _ request: GitHubCreateModalRequest, origin: GitPanelFocusOrigin? = nil
  ) async -> GitHubModalOutcome {
    guard let parentWindow = presentationWindow(origin: origin) else { return .cancelled }
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .create
    createRequest = request
    let panel = makeCreatePanel(request)
    if let retained = retainedCreateValues[request.targetID] {
      applyCreateValue(retained)
      createSelectionDidChange()
    }
    return await presentSheet(panel, parentWindow: parentWindow) {
      request.didPresent()
    }
  }

  func presentMerge(
    _ request: GitHubMergeModalRequest, origin: GitPanelFocusOrigin? = nil
  ) async -> GitHubModalOutcome {
    guard let parentWindow = presentationWindow(origin: origin) else { return .cancelled }
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .merge
    mergeRequest = request
    return await presentSheet(makeMergePanel(request), parentWindow: parentWindow) {
      request.didPresent()
    }
  }

  func presentConfirmation(
    _ request: GitHubConfirmationModalRequest, origin: GitPanelFocusOrigin? = nil
  ) async -> GitHubModalOutcome {
    guard let parentWindow = presentationWindow(origin: origin) else { return .cancelled }
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .confirmation
    confirmationRequest = request
    return await presentSheet(makeConfirmationPanel(request), parentWindow: parentWindow)
  }

  func submitForTesting() { submit() }

  func showTerminationPersistenceFailure() {
    showFailure(
      "Quit was cancelled because the GitHub operation could not be saved. Retry Quit after storage recovers."
    )
  }
  func cancelForTesting() { cancel() }

  func invalidateCreate(formID: String) {
    guard createRequest?.formID == formID else { return }
    clearRetainedCreateValue()
    clearCreateForm()
    finish(.invalidated)
  }

  func revalidateCreate(formID: String) {
    guard createRequest?.formID == formID else { return }
    createSelectionDidChange()
  }

  func updateCreate(
    formID: String, presentation: GitHubCreatePullRequestFormPresentation
  ) -> Bool {
    guard createRequest?.formID == formID, continuation != nil,
      let state = createStateForTesting
    else { return false }
    state.finishLoading(presentation)
    return true
  }

  func failCreateLoading(formID: String, message: String) {
    guard createRequest?.formID == formID, continuation != nil else { return }
    createStateForTesting?.failLoading(message)
    // Nothing is left to validate or submit after a failed load.
    createLoadFailed = true
    submissionIsTerminal = true
    createSelectionIsValid = false
    updateCreateCanSubmit()
  }

  func updateMerge(
    formID: String, presentation: GitHubMergePullRequestFormPresentation
  ) -> Bool {
    guard mergeRequest?.formID == formID, continuation != nil,
      let state = mergeStateForTesting
    else { return false }
    state.apply(presentation)
    mergeFormDidChange()
    return true
  }

  /// The open merge sheet's state for `formID`, or nil once that sheet is gone.
  func openMergeState(formID: String) -> GitHubMergePullRequestFormState? {
    guard mergeRequest?.formID == formID, continuation != nil else { return nil }
    return mergeStateForTesting
  }

  func refreshMerge(
    formID: String, presentation: GitHubMergePullRequestFormPresentation
  ) -> Bool {
    guard let state = openMergeState(formID: formID) else { return false }
    state.refresh(presentation)
    mergeFormDidChange()
    return true
  }

  func failMergeLoading(formID: String, message: String) {
    guard mergeRequest?.formID == formID, continuation != nil else { return }
    mergeStateForTesting?.failLoading(message)
  }

  func invalidateIfNeeded() {
    guard let targetID, let context, continuation != nil,
      !isValid(targetID, context)
    else { return }
    clearRetainedCreateValue()
    clearCreateForm()
    finish(.invalidated)
  }

  func shutdown() {
    createValidationTask?.cancel()
    clearCreateForm()
    createFormValues.removeAll()
    retainedCreateValues.removeAll()
    mergeFormValues.removeAll()
    clearsPresentationReferencesOnCompletion = true
    finish(.invalidated)
    if continuation == nil {
      clearPresentationReferences()
      clearsPresentationReferencesOnCompletion = false
    }
  }

  private func begin(
    targetID: String, context: ActionContextSnapshot, origin: GitPanelFocusOrigin?
  ) -> Bool {
    guard continuation == nil, mode == nil, isValid(targetID, context) else { return false }
    clearPresentationReferences()
    self.targetID = targetID
    self.context = context
    self.origin = origin
    return true
  }

  func presentationWindow(origin: GitPanelFocusOrigin?) -> NSWindow? {
    origin?.windowForPresentation ?? NSApp.keyWindowExceptPopup ?? NSApp.mainWindow
      ?? NSApp.windows.first(where: \.isVisible)
  }

  private func presentSheet(
    _ panel: NSPanel,
    parentWindow: NSWindow,
    didPresent: (@MainActor () -> Void)? = nil
  ) async -> GitHubModalOutcome {
    windowForTesting = panel
    sheetParentWindow = parentWindow
    lifecycleEventsForTesting.append("begin")
    createStateForTesting?.requestTitleFocus()
    applicationUpdateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didUpdateNotification, object: NSApp, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.invalidateIfNeeded() }
    }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      if let beginSheet = Self.beginSheetForTesting {
        beginSheet(parentWindow, panel)
      } else {
        parentWindow.beginSheet(panel)
      }
      if let didPresent {
        Task { @MainActor in didPresent() }
      }
    }
  }

  @objc private func submit() {
    guard let mode, let context, continuation != nil, !submissionIsTerminal else { return }
    let request: ActionRequest
    let confirmation: ActionDispatchConfirmation
    switch mode {
    case .create:
      guard let createRequest else { return }
      let value = createValue()
      guard value.isValid, createCanSubmit else {
        showFailure("Complete the form and resolve the publish requirement.")
        return
      }
      request = ActionRequest(
        id: "github.create_pull_request",
        payload: [
          "target_id": .string(createRequest.targetID),
          "form_id": .string(createRequest.formID),
        ])
      confirmation = .none
      createFormValues[createRequest.formID] = value
    case .merge:
      guard let mergeRequest else { return }
      guard mergeFormIsValid else {
        mergeStateForTesting?.feedback = "Select a valid cleanup combination."
        return
      }
      request = ActionRequest(
        id: "github.merge_pull_request",
        payload: [
          "target_id": .string(mergeRequest.targetID),
          "form_id": .string(mergeRequest.formID),
        ])
      confirmation = .none
      mergeFormValues[mergeRequest.formID] = mergeValue()
    case .confirmation:
      guard let confirmationRequest else { return }
      request = ActionRequest(
        id: confirmationRequest.actionID,
        payload: ["target_id": .string(confirmationRequest.targetID)])
      confirmation = .confirmed(confirmationRequest.prompt.id)
    }
    if mode == .create { createStateForTesting?.feedback = nil }
    let mergeClick = request.id == "github.merge_pull_request" ? Date() : nil
    setPending(true)
    let progress = mergeClick.flatMap(beginMergeProgress)
    let panel = windowForTesting
    let showsResult: @MainActor () -> Bool = { [weak self] in
      guard let self, continuation != nil, windowForTesting === panel, let targetID else {
        return false
      }
      return isValid(targetID, context)
    }
    scheduleSubmission { [weak self] in
      guard let self else { return }
      let result = await GitBellRun.$sheetShowsFailure.withValue(showsResult) {
        await GitHubMergeTiming.$clickAcceptedAt.withValue(mergeClick) {
          await GitHubMergeTiming.$progress.withValue(progress) {
            await self.dispatch(request, context, confirmation)
          }
        }
      }
      guard showsResult() else {
        if windowForTesting === panel {
          clearCreateForm()
          finish(.invalidated)
        }
        GestureFailurePresenter.reportAfterReturn(result)
        return
      }
      switch result {
      case .succeeded:
        self.clearRetainedCreateValue()
        self.clearCreateForm()
        self.finishSucceededSubmission()
      case .unavailable(let unavailable):
        if self.mode == .merge,
          unavailable.diagnosticCode == "github_merge_cleanup_incomplete"
        {
          self.submissionIsTerminal = true
          self.mergeStateForTesting?.showResult(
            title: "Merge completed with cleanup issues",
            details: unavailable.reason)
          self.setPending(false)
          return
        }
        let retryAllowed = self.retryAllowed(for: unavailable)
        if unavailable.diagnosticCode == "github_create_unresolved",
          let targetID = self.targetID
        {
          self.retainedCreateValues[targetID] = self.createValue()
          self.retainsCreateValueOnTerminalCancel = true
        }
        if unavailable.diagnosticCode == "github_create_metadata_incomplete" {
          self.clearRetainedCreateValue()
          self.retainsCreateValueOnTerminalCancel = false
        }
        self.showFailure(
          self.failureMessage(unavailable, retryAllowed: retryAllowed),
          retryAllowed: retryAllowed)
      case .requiresConfirmation(let prompt):
        self.showFailure(prompt.message, retryAllowed: self.mode != .merge)
      case .failed(let failure):
        self.showFailure(failure.message)
      }
    }
  }

  @objc private func cancel() {
    if createLoadFailed {
      // A sheet that never loaded leaves a draft retained from an earlier submission as it was.
    } else if submissionIsTerminal, retainsCreateValueOnTerminalCancel, let targetID {
      retainedCreateValues[targetID] = createValue()
    } else {
      clearRetainedCreateValue()
    }
    clearCreateForm()
    if let formID = mergeRequest?.formID { mergeFormValues.removeValue(forKey: formID) }
    finish(mergeStateForTesting?.isMerged == true ? .succeeded : .cancelled)
  }

  var isPresenting: Bool { continuation != nil }

  func finish(_ outcome: GitHubModalOutcome) {
    guard continuation != nil else { return }
    complete(outcome)
  }

  private func complete(_ outcome: GitHubModalOutcome) {
    guard let continuation, let context else { return }
    self.continuation = nil
    if let applicationUpdateObserver {
      NotificationCenter.default.removeObserver(applicationUpdateObserver)
      self.applicationUpdateObserver = nil
    }
    if let sheetParentWindow, let windowForTesting {
      lifecycleEventsForTesting.append("end")
      if let endSheet = Self.endSheetForTesting {
        endSheet(sheetParentWindow, windowForTesting)
      } else {
        sheetParentWindow.endSheet(windowForTesting)
      }
      self.sheetParentWindow = nil
    }
    if let windowForTesting {
      lifecycleEventsForTesting.append("orderOut")
      windowForTesting.orderOut(nil)
    }
    if isValid(targetID ?? "", context), origin?.isValid(for: context) == true {
      _ = origin?.restore()
    }
    let mergeDidDismiss = self.mergeDidDismiss
    self.mergeDidDismiss = nil
    clearSession()
    continuation.resume(returning: outcome)
    mergeDidDismiss?()
    if clearsPresentationReferencesOnCompletion {
      clearPresentationReferences()
      clearsPresentationReferencesOnCompletion = false
    }
  }

  private func clearSession() {
    createValidationTask?.cancel()
    createValidationTask = nil
    mode = nil
    targetID = nil
    context = nil
    origin = nil
    createRequest = nil
    mergeRequest = nil
    confirmationRequest = nil
    createSelectionIsValid = false
    createCanSubmit = false
    submissionIsTerminal = false
    retainsCreateValueOnTerminalCancel = false
    createLoadFailed = false
  }

  private func clearPresentationReferences() {
    clearSession()
    windowForTesting = nil
    createStateForTesting = nil
    mergeStateForTesting = nil
    confirmationStateForTesting = nil
  }

  private func clearCreateForm() {
    if let formID = createRequest?.formID { createFormValues.removeValue(forKey: formID) }
    createStateForTesting?.clear()
  }

  private func clearRetainedCreateValue() {
    if let targetID { retainedCreateValues.removeValue(forKey: targetID) }
  }

  @objc func createFormDidChange() {
    guard createRequest != nil, !submissionIsTerminal else { return }
    updateCreateCanSubmit()
  }

  @objc func createSelectionDidChange() {
    revalidateCreateSelection(preservingFeedback: false)
  }

  private func revalidateCreateSelection(preservingFeedback: Bool) {
    guard let request = createRequest, !submissionIsTerminal else { return }
    guard createStateForTesting?.isLoading != true else {
      createSelectionIsValid = false
      updateCreateCanSubmit()
      return
    }
    createValidationTask?.cancel()
    createValidationGeneration += 1
    let generation = createValidationGeneration
    let value = createValue()
    createSelectionIsValid = false
    updateCreateCanSubmit()
    if !preservingFeedback { createStateForTesting?.feedback = nil }
    createValidationTask = Task { @MainActor [weak self] in
      let validation = await request.revalidate(value)
      guard let self, !Task.isCancelled,
        generation == self.createValidationGeneration,
        self.createRequest?.formID == request.formID
      else { return }
      self.createSelectionIsValid = validation.selectionIsValid
      self.createStateForTesting?.submitTitle = validation.consequenceTitle
      self.updateCreateCanSubmit()
      if !preservingFeedback {
        self.createStateForTesting?.feedback = validation.feedback
        self.createStateForTesting?.feedbackKind = validation.feedbackKind
      }
    }
  }

  private func updateCreateCanSubmit() {
    let canSubmit = createSelectionIsValid && createValue().isValid
    createCanSubmit = canSubmit
    createStateForTesting?.canSubmit = canSubmit
  }

  @objc func mergeFormDidChange() {
    mergeStateForTesting?.reconcile()
  }

  private var mergeFormIsValid: Bool {
    mergeStateForTesting?.canSubmit == true
  }

  private func showFailure(_ message: String, retryAllowed: Bool = true) {
    switch mode {
    case .create:
      createStateForTesting?.feedback = message
      createStateForTesting?.feedbackKind = .error
    case .merge:
      mergeStateForTesting?.endProgress()
      mergeStateForTesting?.feedback = message
      // Re-read GitHub once so the sheet shows what blocked the merge. Merge waits for it.
      mergeStateForTesting?.refreshRequested = true
    case .confirmation: confirmationStateForTesting?.feedback = message
    case nil: break
    }
    if !retryAllowed {
      submissionIsTerminal = true
      createValidationTask?.cancel()
      createValidationGeneration += 1
      createCanSubmit = false
      createStateForTesting?.canSubmit = false
      mergeStateForTesting?.isTerminal = true
      confirmationStateForTesting?.isTerminal = true
    }
    setPending(false)
    createStateForTesting?.requestTitleFocus()
  }

  static let ownerReceiptPendingCode = "github_owner_receipt_pending"

  private static let outdatedMergeCodes: Set<String> = [
    "github_merge_stale", "stale_github_authority",
  ]

  /// Refusals that left the pull request unmerged. A code not listed here may hide a merge that
  /// went through, so its sheet stays locked.
  private static let retryableMergeCodes = outdatedMergeCodes.union([
    ownerReceiptPendingCode, "github_checkout_pending", "github_merge_not_applied",
    "github_mutation_excluded", "github_remote_unavailable", "github_unreadable",
  ])

  private func retryAllowed(for unavailable: ActionUnavailable) -> Bool {
    switch mode {
    case .create:
      unavailable.diagnosticCode != "github_create_unresolved"
        && unavailable.diagnosticCode != "github_create_metadata_incomplete"
    case .merge: Self.retryableMergeCodes.contains(unavailable.diagnosticCode)
    case .confirmation, nil: false
    }
  }

  private func failureMessage(_ unavailable: ActionUnavailable, retryAllowed: Bool) -> String {
    let message = unavailable.reason
    if mode == .merge, Self.outdatedMergeCodes.contains(unavailable.diagnosticCode) {
      return "This sheet was out of date, so nothing was merged. Try again."
    }
    if retryAllowed { return message }
    switch mode {
    case .create:
      return "\(message) Close this dialog, Sync, and reopen the action before trying again."
    case .merge:
      return "\(message) Close this dialog and Sync before trying again."
    case .confirmation:
      return "\(message)\nClose this dialog and reopen the action before trying again."
    case nil:
      return message
    }
  }

  func setPending(_ pending: Bool) {
    createStateForTesting?.isPending = pending
    mergeStateForTesting?.isPending = pending
    confirmationStateForTesting?.isPending = pending
    if !pending { mergeFormDidChange() }
  }

  func createFormValue(_ formID: String) -> GitHubCreatePullRequestFormValue? {
    createFormValues[formID]
  }

  func activeCreateFormValue(_ formID: String) -> GitHubCreatePullRequestFormValue? {
    guard createRequest?.formID == formID else { return nil }
    return createValue()
  }

  func invalidateCreateValidation(formID: String) {
    guard createRequest?.formID == formID else { return }
    createSelectionIsValid = false
    createCanSubmit = false
    createStateForTesting?.canSubmit = false
    revalidateCreateSelection(preservingFeedback: true)
  }

  func mergeFormValue(_ formID: String) -> GitHubMergePullRequestFormValue? {
    mergeFormValues[formID]
  }
}
