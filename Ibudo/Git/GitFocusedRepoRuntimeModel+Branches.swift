import IbudoCommands
import IbudoCore

enum GitFocusedRepoBranchWorkflow: Equatable {
  case rename(GitCurrentBranchTarget)
  case checkoutRemote(GitRemoteBranchTarget)
}

struct GitFocusedRepoBranchPresentation: Equatable {
  let workflow: GitFocusedRepoBranchWorkflow
  let capturedContext: ActionContextSnapshot
}

enum GitFocusedRepoBranchOrigin: Equatable {
  case modal(GitFocusedRepoBranchPresentation)
  case picker
}

struct GitFocusedRepoBranchSubmission: Equatable {
  let origin: GitFocusedRepoBranchOrigin
  let target: GitBranchWorkflowTarget
  let capturedContext: ActionContextSnapshot
  let submittedName: String?
  var failure: GitFocusedRepoInlineFailure?
}

@MainActor
final class GitFocusedRepoBranchOperationState {
  struct Notification {
    let operationID: GitOperationID
    let failure: GitFocusedRepoInlineFailure
  }

  var activeOperationID: GitOperationID?
  var presentation: GitFocusedRepoBranchPresentation?
  var submission: GitFocusedRepoBranchSubmission?
  var notification: Notification?

  func detach() {
    activeOperationID = nil
    presentation = nil
    submission = nil
    notification = nil
  }
}

@MainActor
extension GitFocusedRepoRuntimeModel {
  var isBranchMutationPending: Bool {
    _ = panelPresentationRevision
    return branchOperationState.activeOperationID != nil
  }

  var branchPresentation: GitFocusedRepoBranchPresentation? {
    _ = panelPresentationRevision
    return branchOperationState.presentation
  }

  var branchInlineNotification: GitFocusedRepoInlineFailure? {
    _ = panelPresentationRevision
    return branchOperationState.submission?.failure
      ?? branchOperationState.notification?.failure
  }

  var branchSubmission: GitFocusedRepoBranchSubmission? {
    _ = panelPresentationRevision
    return branchOperationState.submission
  }

  func presentBranchWorkflow(
    _ workflow: GitFocusedRepoBranchWorkflow,
    capturedContext: ActionContextSnapshot
  ) {
    branchOperationState.presentation = GitFocusedRepoBranchPresentation(
      workflow: workflow,
      capturedContext: capturedContext
    )
    branchOperationState.notification = nil
    invalidatePanelPresentation()
  }

  func cancelBranchPresentation() {
    guard
      branchOperationState.presentation != nil
        || branchOperationState.submission != nil
        || branchOperationState.notification != nil
    else {
      return
    }
    branchOperationState.presentation = nil
    branchOperationState.submission = nil
    branchOperationState.notification = nil
    invalidatePanelPresentation()
  }

  func detachBranchProjection() {
    guard
      branchOperationState.activeOperationID != nil
        || branchOperationState.presentation != nil
        || branchOperationState.submission != nil
        || branchOperationState.notification != nil
    else {
      return
    }
    branchOperationState.detach()
    invalidatePanelPresentation()
  }

  func beginBranchOperation(_ operationID: GitOperationID) {
    branchOperationState.activeOperationID = operationID
    branchOperationState.notification = nil
    invalidatePanelPresentation()
  }

  func finishBranchOperation(_ operationID: GitOperationID) {
    guard branchOperationState.activeOperationID == operationID else { return }
    branchOperationState.activeOperationID = nil
    if branchOperationState.submission?.failure == nil {
      branchOperationState.presentation = nil
      branchOperationState.submission = nil
    }
    invalidatePanelPresentation()
  }

  func prepareBranchSubmission(
    target: GitBranchWorkflowTarget,
    capturedContext: ActionContextSnapshot
  ) {
    let origin =
      branchOperationState.presentation.map(GitFocusedRepoBranchOrigin.modal)
      ?? .picker
    branchOperationState.submission = GitFocusedRepoBranchSubmission(
      origin: origin,
      target: target,
      capturedContext: capturedContext,
      submittedName: target.submittedName,
      failure: nil
    )
    branchOperationState.notification = nil
    invalidatePanelPresentation()
  }

  func prepareRejectedBranchSubmission(
    target: GitBranchWorkflowTarget,
    capturedContext: ActionContextSnapshot,
    actionID: ActionID,
    unavailable: ActionUnavailable
  ) {
    prepareBranchSubmission(target: target, capturedContext: capturedContext)
    branchOperationState.submission?.failure = GitFocusedRepoInlineFailure(
      actionID: actionID,
      diagnosticCode: unavailable.diagnosticCode,
      message: unavailable.reason,
      recovery: "Review the branch name or repository state and try again."
    )
    invalidatePanelPresentation()
  }

  func publishBranchFailure(
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    message: String
  ) {
    guard branchOperationState.activeOperationID == operationID else { return }
    let failure = GitFocusedRepoInlineFailure(
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      message: message,
      recovery: "Review the current branches and try again."
    )
    if branchOperationState.submission != nil {
      branchOperationState.submission?.failure = failure
      invalidatePanelPresentation()
      return
    }
    branchOperationState.notification = .init(
      operationID: operationID,
      failure: failure
    )
    invalidatePanelPresentation()
  }

  func publishBranchReconciliationFailure(
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    message: String
  ) {
    guard branchOperationState.activeOperationID == operationID else { return }
    branchOperationState.notification = .init(
      operationID: operationID,
      failure: GitFocusedRepoInlineFailure(
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        message: message,
        recovery: "Refresh the current branches."
      )
    )
    invalidatePanelPresentation()
  }
}

extension GitBranchWorkflowTarget {
  fileprivate var submittedName: String? {
    switch self {
    case .create(let target):
      target.name
    case .rename(let target):
      target.newName
    case .checkoutRemote(let target):
      target.localName
    case .switchLocal, .delete, .fastForward, .setUpstream, .unsetUpstream:
      nil
    }
  }
}
