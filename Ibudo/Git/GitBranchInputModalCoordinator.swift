import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore

enum GitBranchInputModalOrigin: Sendable, Equatable {
  case panel
  case palette
}

enum GitBranchInputModalWorkflow: Sendable, Equatable {
  case rename(
    repositoryID: GitRepositoryID,
    currentFullRefName: String,
    proposedName: String
  )
  case checkoutRemote(
    repositoryID: GitRepositoryID,
    remoteFullRefName: String,
    proposedName: String
  )
}

struct GitBranchInputModalRequest: Sendable, Equatable {
  let workflow: GitBranchInputModalWorkflow
  let context: ActionContextSnapshot
  let origin: GitBranchInputModalOrigin

  var repositoryID: GitRepositoryID {
    switch workflow {
    case .rename(let repositoryID, _, _), .checkoutRemote(let repositoryID, _, _):
      repositoryID
    }
  }
}

extension GitBranchInputModalRequest {
  init(
    presentation: GitFocusedRepoBranchPresentation,
    origin: GitBranchInputModalOrigin
  ) {
    let workflow: GitBranchInputModalWorkflow
    switch presentation.workflow {
    case .rename(let target):
      workflow = .rename(
        repositoryID: target.repositoryID,
        currentFullRefName: target.fullRefName,
        proposedName: String(target.fullRefName.dropFirst("refs/heads/".count))
      )
    case .checkoutRemote(let target):
      workflow = .checkoutRemote(
        repositoryID: target.repositoryID,
        remoteFullRefName: target.fullRefName,
        proposedName: target.proposedLocalName
      )
    }
    self.init(workflow: workflow, context: presentation.capturedContext, origin: origin)
  }
}

enum GitBranchInputModalOutcome: Sendable, Equatable {
  case succeeded
  case cancelled
  case invalidated
}

typealias GitBranchInputModalDispatch =
  @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionDispatchResult

@MainActor
private var pendingGitBranchPanelFocusOrigin:
  (context: ActionContextSnapshot, origin: GitPanelFocusOrigin)?

@MainActor
func registerGitBranchPanelFocusOrigin(
  _ origin: GitPanelFocusOrigin?,
  context: ActionContextSnapshot,
  request: ActionRequest
) {
  guard
    let origin,
    request.id == ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue)
      || request.id == ActionID(GitBranchActionID.openCheckoutRemoteBranchModal.rawValue)
  else {
    return
  }
  pendingGitBranchPanelFocusOrigin = (context, origin)
}

@MainActor
func takeGitBranchPanelFocusOrigin(
  context: ActionContextSnapshot
) -> GitPanelFocusOrigin? {
  guard pendingGitBranchPanelFocusOrigin?.context == context else { return nil }
  let origin = pendingGitBranchPanelFocusOrigin?.origin
  pendingGitBranchPanelFocusOrigin = nil
  return origin
}

@MainActor
final class GitBranchInputModalCoordinator: NSObject {
  private let dispatch: GitBranchInputModalDispatch
  private let restoreFocus: @MainActor (ActionContextSnapshot) -> Void
  private let isValid: @MainActor (GitBranchInputModalRequest) -> Bool
  private var request: GitBranchInputModalRequest?
  private var continuation: CheckedContinuation<GitBranchInputModalOutcome, Never>?
  private var pendingOutcome: GitBranchInputModalOutcome?
  private weak var sheetParentWindow: NSWindow?
  private var clearsPresentationReferencesOnCompletion = false
  private var focusCompletion: (@MainActor () -> Void)?
  private var applicationUpdateObserver: NSObjectProtocol?
  private(set) var requestForTesting: GitBranchInputModalRequest?
  private(set) var windowForTesting: NSPanel?
  static var beginSheetForTesting: (@MainActor (NSWindow, NSPanel, @escaping @MainActor () -> Void) -> Void)?
  static var endSheetForTesting: (@MainActor (NSWindow, NSPanel) -> Void)?
  private(set) var inputForTesting: NSTextField?
  private(set) var detailForTesting: NSTextField?
  private(set) var feedbackForTesting: NSTextField?
  private(set) var submitButtonForTesting: NSButton?
  private(set) var cancelButtonForTesting: NSButton?

  init(
    dispatch: @escaping GitBranchInputModalDispatch,
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void,
    isValid: @escaping @MainActor (GitBranchInputModalRequest) -> Bool = { _ in true }
  ) {
    self.dispatch = dispatch
    self.restoreFocus = restoreFocus
    self.isValid = isValid
  }

  func present(
    _ request: GitBranchInputModalRequest,
    parentWindow: NSWindow? = nil,
    focusCompletion: (@MainActor () -> Void)? = nil
  ) async -> GitBranchInputModalOutcome {
    guard continuation == nil else {
      focusCompletion?()
      return .cancelled
    }
    guard isValid(request) else {
      focusCompletion?()
      return .invalidated
    }
    guard
      let parentWindow = parentWindow ?? NSApp.keyWindowExceptPopup ?? NSApp.mainWindow
        ?? NSApp.windows.first(where: \.isVisible)
    else {
      focusCompletion?()
      return .cancelled
    }
    self.request = request
    requestForTesting = request
    self.focusCompletion = focusCompletion
    let panel = makePanel(request)
    windowForTesting = panel
    sheetParentWindow = parentWindow
    applicationUpdateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didUpdateNotification,
      object: NSApp,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.invalidateIfNeeded()
      }
    }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      if let beginSheet = Self.beginSheetForTesting {
        beginSheet(parentWindow, panel) { [weak self] in
          self?.sheetDidEnd()
        }
      } else {
        parentWindow.beginSheet(panel) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.sheetDidEnd()
          }
        }
      }
      panel.makeFirstResponder(inputForTesting)
    }
  }

  func submitForTesting() {
    submit()
  }

  func cancelForTesting() {
    cancel()
  }

  func invalidateIfNeeded() {
    guard let request, continuation != nil, !isValid(request) else { return }
    finish(.invalidated)
  }

  func shutdown() {
    pendingGitBranchPanelFocusOrigin = nil
    clearsPresentationReferencesOnCompletion = true
    finish(.invalidated)
    if continuation == nil {
      clearPresentationReferences()
      clearsPresentationReferencesOnCompletion = false
    }
  }

  @objc private func submit() {
    guard let request, let input = inputForTesting, continuation != nil else { return }
    guard isValid(request) else {
      finish(.invalidated)
      return
    }
    let name = input.stringValue
    setPending(true)
    feedbackForTesting?.isHidden = true
    let action = actionRequest(workflow: request.workflow, name: name)
    Task { @MainActor in
      let result = await GitBellRun.$sheetShowsFailure.withValue({ [weak self] in
        self?.continuation != nil && self?.isValid(request) == true
      }) {
        await dispatch(action, request.context)
      }
      guard isValid(request) else {
        finish(.invalidated)
        GestureFailurePresenter.reportAfterReturn(result)
        return
      }
      switch result {
      case .succeeded:
        finish(.succeeded)
      case .unavailable(let unavailable):
        showFailure(unavailable.reason)
      case .requiresConfirmation(let confirmation):
        showFailure(confirmation.message)
      case .failed(let failure):
        showFailure(failure.message)
      }
    }
  }

  @objc private func cancel() {
    finish(.cancelled)
  }

  private func finish(_ outcome: GitBranchInputModalOutcome) {
    guard continuation != nil, request != nil, pendingOutcome == nil else { return }
    pendingOutcome = outcome
    if let sheetParentWindow, let windowForTesting {
      if let endSheet = Self.endSheetForTesting {
        endSheet(sheetParentWindow, windowForTesting)
      } else {
        sheetParentWindow.endSheet(windowForTesting)
      }
    } else {
      windowForTesting?.orderOut(nil)
      complete(outcome)
    }
  }

  private func sheetDidEnd() {
    sheetParentWindow = nil
    complete(pendingOutcome ?? .cancelled)
  }

  private func complete(_ outcome: GitBranchInputModalOutcome) {
    guard let continuation, let request else { return }
    self.continuation = nil
    self.request = nil
    pendingOutcome = nil
    if let applicationUpdateObserver {
      NotificationCenter.default.removeObserver(applicationUpdateObserver)
      self.applicationUpdateObserver = nil
    }
    if let focusCompletion {
      self.focusCompletion = nil
      focusCompletion()
    } else {
      restoreFocus(request.context)
    }
    continuation.resume(returning: outcome)
    if clearsPresentationReferencesOnCompletion {
      clearPresentationReferences()
      clearsPresentationReferencesOnCompletion = false
    }
  }

  private func clearPresentationReferences() {
    requestForTesting = nil
    windowForTesting = nil
    inputForTesting = nil
    detailForTesting = nil
    feedbackForTesting = nil
    submitButtonForTesting = nil
    cancelButtonForTesting = nil
  }

  private func showFailure(_ message: String) {
    if let feedback = feedbackForTesting, let panel = windowForTesting,
      let content = panel.contentView
    {
      feedback.stringValue = message
      feedback.isHidden = false
      let needed = feedback.sizeThatFits(
        NSSize(width: feedback.frame.width, height: .greatestFiniteMagnitude)
      ).height
      if needed > feedback.frame.height {
        panel.setContentSize(
          NSSize(
            width: content.frame.width,
            height: content.frame.height + needed - feedback.frame.height))
      }
    }
    setPending(false)
    windowForTesting?.makeFirstResponder(inputForTesting)
  }

  private func setPending(_ pending: Bool) {
    inputForTesting?.isEnabled = !pending
    submitButtonForTesting?.isEnabled = !pending
    cancelButtonForTesting?.isEnabled = !pending
  }

  private func makePanel(_ request: GitBranchInputModalRequest) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 210),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    panel.title = title(request.workflow)
    panel.isReleasedWhenClosed = false
    let content = NSView(frame: panel.contentView?.bounds ?? .zero)
    content.autoresizingMask = [.width, .height]

    let detail = label(
      detail(request.workflow), frame: NSRect(x: 24, y: 145, width: 372, height: 36))
    detail.maximumNumberOfLines = 2
    detail.autoresizingMask = .minYMargin
    content.addSubview(detail)
    detailForTesting = detail

    let input = NSTextField(string: proposedName(request.workflow))
    input.font = IbudoTheme.uiFont(size: 12)
    input.frame = NSRect(x: 24, y: 105, width: 372, height: 26)
    input.autoresizingMask = .minYMargin
    input.target = self
    input.action = #selector(submit)
    input.cell?.sendsActionOnEndEditing = false
    input.setAccessibilityLabel("Branch name")
    content.addSubview(input)
    inputForTesting = input

    let feedback = ThemeTextField(labelWithString: "")
    feedback.frame = NSRect(x: 24, y: 67, width: 372, height: 30)
    feedback.lineBreakMode = .byWordWrapping
    feedback.font = IbudoTheme.uiFont(size: 11)
    feedback.role = .error
    feedback.maximumNumberOfLines = 0
    feedback.autoresizingMask = .height
    feedback.isHidden = true
    content.addSubview(feedback)
    feedbackForTesting = feedback

    let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
    cancel.font = IbudoTheme.uiFont(size: 12)
    cancel.frame = NSRect(x: 218, y: 20, width: 84, height: 32)
    cancel.keyEquivalent = "\u{1b}"
    content.addSubview(cancel)
    cancelButtonForTesting = cancel

    let submit = NSButton(
      title: submitTitle(request.workflow), target: self, action: #selector(submit))
    submit.font = IbudoTheme.uiFont(size: 12)
    submit.frame = NSRect(x: 310, y: 20, width: 86, height: 32)
    submit.keyEquivalent = "\r"
    content.addSubview(submit)
    submitButtonForTesting = submit
    panel.contentView = content
    return panel
  }

  private func label(_ value: String, frame: NSRect) -> NSTextField {
    let field = NSTextField(labelWithString: value)
    field.font = IbudoTheme.uiFont(size: 12)
    field.frame = frame
    field.lineBreakMode = .byWordWrapping
    return field
  }

  private func actionRequest(
    workflow: GitBranchInputModalWorkflow,
    name: String
  ) -> ActionRequest {
    switch workflow {
    case .rename(let repositoryID, let currentFullRefName, _):
      ActionRequest(
        id: ActionID(GitBranchActionID.renameCurrentBranch.rawValue),
        payload: [
          "repository_id": .string(repositoryID.root),
          "current_full_ref_name": .string(currentFullRefName),
          "new_name": .string(name),
        ]
      )
    case .checkoutRemote(let repositoryID, let remoteFullRefName, _):
      ActionRequest(
        id: ActionID(GitBranchActionID.checkoutRemoteBranch.rawValue),
        payload: [
          "repository_id": .string(repositoryID.root),
          "remote_full_ref_name": .string(remoteFullRefName),
          "local_name": .string(name),
        ]
      )
    }
  }

  private func title(_ workflow: GitBranchInputModalWorkflow) -> String {
    switch workflow {
    case .rename: "Rename Current Branch"
    case .checkoutRemote: "Checkout Remote Branch"
    }
  }

  private func detail(_ workflow: GitBranchInputModalWorkflow) -> String {
    switch workflow {
    case .rename:
      "Enter a new name for the current branch."
    case .checkoutRemote(_, let remoteFullRefName, _):
      "Remote branch: \(remoteFullRefName)"
    }
  }

  private func proposedName(_ workflow: GitBranchInputModalWorkflow) -> String {
    switch workflow {
    case .rename(_, _, let proposedName), .checkoutRemote(_, _, let proposedName):
      proposedName
    }
  }

  private func submitTitle(_ workflow: GitBranchInputModalWorkflow) -> String {
    switch workflow {
    case .rename: "Rename"
    case .checkoutRemote: "Checkout"
    }
  }
}
