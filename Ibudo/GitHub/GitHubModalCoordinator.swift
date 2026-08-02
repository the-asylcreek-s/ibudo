import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore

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
  let revalidate:
    @MainActor @Sendable (
      GitHubCreatePullRequestFormValue
    ) async -> GitHubCreatePullRequestFormValidation

  init(
    targetID: String, formID: String, context: ActionContextSnapshot,
    presentation: GitHubCreatePullRequestFormPresentation,
    revalidate:
      @escaping @MainActor @Sendable (
        GitHubCreatePullRequestFormValue
      ) async -> GitHubCreatePullRequestFormValidation = { value in
        GitHubCreatePullRequestFormValidation(
          consequenceTitle: "Create PR", canSubmit: value.isValid)
      }
  ) {
    self.targetID = targetID
    self.formID = formID
    self.context = context
    self.presentation = presentation
    self.revalidate = revalidate
  }
}

struct GitHubMergeModalRequest: Sendable {
  let targetID: String
  let formID: String
  let context: ActionContextSnapshot
  let presentation: GitHubMergePullRequestFormPresentation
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
  private var modalSession: NSApplication.ModalSession?
  private var pendingOutcome: GitHubModalOutcome?
  private var isRunningModalSession = false
  private var modalSessionTimer: Timer?
  private var clearsPresentationReferencesOnCompletion = false
  private var origin: GitPanelFocusOrigin?
  private var applicationUpdateObserver: NSObjectProtocol?
  private var createValidationTask: Task<Void, Never>?
  private var createValidationGeneration = 0
  private var createCanSubmit = false
  private var submissionIsTerminal = false
  private var createRequest: GitHubCreateModalRequest?
  var mergeRequest: GitHubMergeModalRequest?
  private var confirmationRequest: GitHubConfirmationModalRequest?
  private var mergeConfirmationPrompt: ActionConfirmationPrompt?

  var windowForTesting: NSPanel?
  var titleForTesting: NSTextField?
  var bodyForTesting: NSTextView?
  var baseForTesting: NSTextField?
  var draftForTesting: NSButton?
  var remoteForTesting: NSPopUpButton?
  var methodForTesting: NSPopUpButton?
  var deleteLocalForTesting: NSButton?
  var deleteRemoteForTesting: NSButton?
  var switchForTesting: NSButton?
  var switchTargetForTesting: NSPopUpButton?
  var detailForTesting: NSTextField?
  var feedbackForTesting: NSTextField?
  var submitButtonForTesting: NSButton?
  var cancelButtonForTesting: NSButton?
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
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .create
    createRequest = request
    let panel = makeCreatePanel(request)
    if let retained = retainedCreateValues[request.targetID] {
      applyCreateValue(retained)
      createFormDidChange()
    }
    return await present(panel)
  }

  func presentMerge(
    _ request: GitHubMergeModalRequest, origin: GitPanelFocusOrigin? = nil
  ) async -> GitHubModalOutcome {
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .merge
    mergeRequest = request
    return await present(makeMergePanel(request))
  }

  func presentConfirmation(
    _ request: GitHubConfirmationModalRequest, origin: GitPanelFocusOrigin? = nil
  ) async -> GitHubModalOutcome {
    guard begin(targetID: request.targetID, context: request.context, origin: origin) else {
      return .cancelled
    }
    mode = .confirmation
    confirmationRequest = request
    return await present(makeConfirmationPanel(request))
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

  private func present(_ panel: NSPanel) async -> GitHubModalOutcome {
    windowForTesting = panel
    lifecycleEventsForTesting.append("begin")
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    modalSession = NSApp.beginModalSession(for: panel)
    panel.makeFirstResponder(titleForTesting ?? submitButtonForTesting)
    applicationUpdateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didUpdateNotification, object: NSApp, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.invalidateIfNeeded() }
    }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.driveModalSession() }
      }
      self.modalSessionTimer = timer
      RunLoop.main.add(timer, forMode: .common)
      self.driveModalSession()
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
        showFailure("Select a valid cleanup combination.")
        return
      }
      request = ActionRequest(
        id: "github.merge_pull_request",
        payload: [
          "target_id": .string(mergeRequest.targetID),
          "form_id": .string(mergeRequest.formID),
        ])
      confirmation = mergeConfirmationPrompt.map { .confirmed($0.id) } ?? .none
      mergeFormValues[mergeRequest.formID] = mergeValue()
    case .confirmation:
      guard let confirmationRequest else { return }
      request = ActionRequest(
        id: confirmationRequest.actionID,
        payload: ["target_id": .string(confirmationRequest.targetID)])
      confirmation = .confirmed(confirmationRequest.prompt.id)
    }
    setPending(true)
    scheduleSubmission { [weak self] in
      guard let self else { return }
      let result = await self.dispatch(request, context, confirmation)
      guard let targetID = self.targetID, self.isValid(targetID, context) else {
        self.clearCreateForm()
        self.finish(.invalidated)
        return
      }
      switch result {
      case .succeeded:
        self.clearRetainedCreateValue()
        self.clearCreateForm()
        if let formID = self.mergeRequest?.formID {
          self.mergeFormValues.removeValue(forKey: formID)
        }
        self.finish(.succeeded)
      case .unavailable(let unavailable):
        let retryAllowed = self.retryAllowed(for: unavailable)
        if unavailable.diagnosticCode == "github_create_unresolved",
          let targetID = self.targetID
        {
          self.retainedCreateValues[targetID] = self.createValue()
        }
        self.showFailure(
          self.retainedFailureMessage(unavailable.reason, retryAllowed: retryAllowed),
          retryAllowed: retryAllowed)
      case .requiresConfirmation(let prompt):
        if self.mode == .merge {
          self.mergeConfirmationPrompt = prompt
          self.showFailure(prompt.message, retryAllowed: true)
          self.submitButtonForTesting?.title = "Confirm Merge"
          self.methodForTesting?.isEnabled = false
          self.deleteLocalForTesting?.isEnabled = false
          self.deleteRemoteForTesting?.isEnabled = false
          self.switchForTesting?.isEnabled = false
          self.switchTargetForTesting?.isEnabled = false
        } else {
          self.showFailure(prompt.message)
        }
      case .failed(let failure):
        self.showFailure(failure.message)
      }
    }
  }

  @objc private func cancel() {
    if submissionIsTerminal, mode == .create, let targetID {
      retainedCreateValues[targetID] = createValue()
    } else {
      clearRetainedCreateValue()
    }
    clearCreateForm()
    if let formID = mergeRequest?.formID { mergeFormValues.removeValue(forKey: formID) }
    finish(.cancelled)
  }

  private func finish(_ outcome: GitHubModalOutcome) {
    guard continuation != nil, pendingOutcome == nil else { return }
    pendingOutcome = outcome
    if isRunningModalSession {
      lifecycleEventsForTesting.append("stop")
      NSApp.stopModal(withCode: .stop)
    } else {
      complete(outcome)
    }
  }

  private func driveModalSession() {
    guard continuation != nil, pendingOutcome == nil, let modalSession else { return }
    isRunningModalSession = true
    let response = NSApp.runModalSession(modalSession)
    isRunningModalSession = false
    if let pendingOutcome {
      complete(pendingOutcome)
    } else if response != .continue {
      complete(.cancelled)
    }
  }

  private func complete(_ outcome: GitHubModalOutcome) {
    guard let continuation, let context else { return }
    self.continuation = nil
    pendingOutcome = nil
    modalSessionTimer?.invalidate()
    modalSessionTimer = nil
    if let applicationUpdateObserver {
      NotificationCenter.default.removeObserver(applicationUpdateObserver)
      self.applicationUpdateObserver = nil
    }
    if let modalSession {
      lifecycleEventsForTesting.append("end")
      NSApp.endModalSession(modalSession)
      self.modalSession = nil
    }
    if let windowForTesting {
      lifecycleEventsForTesting.append("orderOut")
      windowForTesting.orderOut(nil)
    }
    if isValid(targetID ?? "", context), origin?.isValid(for: context) == true {
      _ = origin?.restore()
    }
    clearSession()
    continuation.resume(returning: outcome)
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
    mergeConfirmationPrompt = nil
    submissionIsTerminal = false
  }

  private func clearPresentationReferences() {
    clearSession()
    windowForTesting = nil
    titleForTesting = nil
    bodyForTesting = nil
    baseForTesting = nil
    draftForTesting = nil
    remoteForTesting = nil
    methodForTesting = nil
    deleteLocalForTesting = nil
    deleteRemoteForTesting = nil
    switchForTesting = nil
    switchTargetForTesting = nil
    detailForTesting = nil
    feedbackForTesting = nil
    submitButtonForTesting = nil
    cancelButtonForTesting = nil
  }

  private func clearCreateForm() {
    if let formID = createRequest?.formID { createFormValues.removeValue(forKey: formID) }
    titleForTesting?.stringValue = ""
    bodyForTesting?.string = ""
  }

  private func clearRetainedCreateValue() {
    if let targetID { retainedCreateValues.removeValue(forKey: targetID) }
  }

  @objc func createFormDidChange() {
    guard let request = createRequest, !submissionIsTerminal else { return }
    createValidationTask?.cancel()
    createValidationGeneration += 1
    let generation = createValidationGeneration
    let value = createValue()
    createCanSubmit = false
    submitButtonForTesting?.isEnabled = false
    createValidationTask = Task { @MainActor [weak self] in
      let validation = await request.revalidate(value)
      guard let self, !Task.isCancelled,
        generation == self.createValidationGeneration,
        self.createRequest?.formID == request.formID
      else { return }
      self.createCanSubmit = validation.canSubmit
      self.submitButtonForTesting?.title = validation.consequenceTitle
      self.submitButtonForTesting?.isEnabled = validation.canSubmit
    }
  }

  @objc func mergeFormDidChange() {
    guard let presentation = mergeRequest?.presentation else { return }
    let switchSelected =
      switchForTesting?.state == .on
      && presentation.switchTargets.contains(
        switchTargetForTesting?.titleOfSelectedItem ?? "")
    switchTargetForTesting?.isEnabled = switchSelected
    let localEnabled =
      presentation.canDeleteLocalHead
      && (!presentation.requiresSwitchForLocalDeletion || switchSelected)
    deleteLocalForTesting?.isEnabled = localEnabled
    if !localEnabled { deleteLocalForTesting?.state = .off }
    submitButtonForTesting?.isEnabled =
      !submissionIsTerminal
      && presentation.isSubmissionEnabled
      && mergeFormIsValid
  }

  private var mergeFormIsValid: Bool {
    guard let presentation = mergeRequest?.presentation else { return false }
    let value = mergeValue()
    if value.deleteLocalHead {
      guard presentation.canDeleteLocalHead else { return false }
      if presentation.requiresSwitchForLocalDeletion {
        guard let target = value.switchTarget,
          presentation.switchTargets.contains(target)
        else { return false }
      }
    }
    if value.deleteRemoteHead && !presentation.canDeleteRemoteHead { return false }
    if let target = value.switchTarget,
      !presentation.switchTargets.contains(target)
    {
      return false
    }
    return true
  }

  private func showFailure(_ message: String, retryAllowed: Bool = true) {
    feedbackForTesting?.stringValue = message
    feedbackForTesting?.isHidden = false
    if !retryAllowed {
      submissionIsTerminal = true
      createValidationTask?.cancel()
      createValidationGeneration += 1
      createCanSubmit = false
    }
    setPending(false)
    windowForTesting?.makeFirstResponder(titleForTesting ?? submitButtonForTesting)
  }

  private func retryAllowed(for unavailable: ActionUnavailable) -> Bool {
    mode == .create && unavailable.diagnosticCode != "github_create_unresolved"
  }

  private func retainedFailureMessage(_ message: String, retryAllowed: Bool) -> String {
    if retryAllowed { return message }
    switch mode {
    case .create:
      return "\(message) Close this dialog, Sync, and reopen the action before trying again."
    case .merge:
      return "\(message) Close this dialog and Sync before trying again."
    case .confirmation:
      return "\(message) Close this dialog and reopen the action before trying again."
    case nil:
      return message
    }
  }

  private func setPending(_ pending: Bool) {
    [titleForTesting, baseForTesting].forEach { $0?.isEnabled = !pending }
    bodyForTesting?.isEditable = !pending
    [draftForTesting, cancelButtonForTesting].forEach { $0?.isEnabled = !pending }
    let modeAllowsSubmission =
      switch mode {
      case .create: createCanSubmit
      case .merge: mergeRequest?.presentation.isSubmissionEnabled == true
      case .confirmation: true
      case nil: false
      }
    let submissionAllowed = !submissionIsTerminal && modeAllowsSubmission
    submitButtonForTesting?.isEnabled = !pending && submissionAllowed
    remoteForTesting?.isEnabled = !pending
    methodForTesting?.isEnabled = !pending
    if case .merge = mode {
      deleteRemoteForTesting?.isEnabled =
        !pending
        && mergeRequest?.presentation.canDeleteRemoteHead == true
      switchForTesting?.isEnabled =
        !pending
        && mergeRequest?.presentation.switchTargets.isEmpty == false
      if pending {
        deleteLocalForTesting?.isEnabled = false
        switchTargetForTesting?.isEnabled = false
      } else {
        mergeFormDidChange()
      }
    }
  }

  func createFormValue(_ formID: String) -> GitHubCreatePullRequestFormValue? {
    createFormValues[formID]
  }

  func invalidateCreateValidation(formID: String) {
    guard createRequest?.formID == formID else { return }
    createCanSubmit = false
    submitButtonForTesting?.isEnabled = false
    createFormDidChange()
  }

  func mergeFormValue(_ formID: String) -> GitHubMergePullRequestFormValue? {
    mergeFormValues[formID]
  }
}
