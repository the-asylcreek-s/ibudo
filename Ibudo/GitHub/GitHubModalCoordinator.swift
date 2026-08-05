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
  let didPresent: @MainActor @Sendable () -> Void
  let revalidate:
    @MainActor @Sendable (
      GitHubCreatePullRequestFormValue
    ) async -> GitHubCreatePullRequestFormValidation

  init(
    targetID: String, formID: String, context: ActionContextSnapshot,
    presentation: GitHubCreatePullRequestFormPresentation,
    didPresent: @escaping @MainActor @Sendable () -> Void = {},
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
    self.didPresent = didPresent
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
  private weak var sheetParentWindow: NSWindow?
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
    guard
      let parentWindow = origin?.windowForPresentation ?? NSApp.keyWindow ?? NSApp.mainWindow
        ?? NSApp.windows.first(where: \.isVisible)
    else { return .cancelled }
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
    return await presentCreateSheet(panel, parentWindow: parentWindow, request: request)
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

  func revalidateCreate(formID: String) {
    guard createRequest?.formID == formID else { return }
    createFormDidChange()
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
    let centeredOverOrigin =
      if let origin, let context, origin.isValid(for: context) {
        origin.centerForPresentation(panel)
      } else {
        false
      }
    if !centeredOverOrigin {
      panel.center()
    }
    panel.makeKeyAndOrderFront(nil)
    modalSession = NSApp.beginModalSession(for: panel)
    createStateForTesting?.requestTitleFocus()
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

  private func presentCreateSheet(
    _ panel: NSPanel, parentWindow: NSWindow, request: GitHubCreateModalRequest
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
      parentWindow.beginSheet(panel)
      Task { @MainActor in request.didPresent() }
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
          self.mergeStateForTesting?.submitTitle = "Confirm Merge"
          self.mergeStateForTesting?.locksOptions = true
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
    if let sheetParentWindow, let windowForTesting {
      lifecycleEventsForTesting.append("end")
      sheetParentWindow.endSheet(windowForTesting)
      self.sheetParentWindow = nil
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
    guard let request = createRequest, !submissionIsTerminal else { return }
    createValidationTask?.cancel()
    createValidationGeneration += 1
    let generation = createValidationGeneration
    let value = createValue()
    createCanSubmit = false
    createStateForTesting?.canSubmit = false
    createValidationTask = Task { @MainActor [weak self] in
      let validation = await request.revalidate(value)
      guard let self, !Task.isCancelled,
        generation == self.createValidationGeneration,
        self.createRequest?.formID == request.formID
      else { return }
      self.createCanSubmit = validation.canSubmit
      self.createStateForTesting?.submitTitle = validation.consequenceTitle
      self.createStateForTesting?.canSubmit = validation.canSubmit
    }
  }

  @objc func mergeFormDidChange() {
    mergeStateForTesting?.reconcile()
  }

  private var mergeFormIsValid: Bool {
    mergeStateForTesting?.canSubmit == true
  }

  private func showFailure(_ message: String, retryAllowed: Bool = true) {
    switch mode {
    case .create: createStateForTesting?.feedback = message
    case .merge: mergeStateForTesting?.feedback = message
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
    createCanSubmit = false
    createStateForTesting?.canSubmit = false
    createFormDidChange()
  }

  func mergeFormValue(_ formID: String) -> GitHubMergePullRequestFormValue? {
    mergeFormValues[formID]
  }
}
