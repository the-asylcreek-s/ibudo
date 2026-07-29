import IbudoCommands
import IbudoCore

@MainActor
final class GitFocusedRepoStashOperationState {
  struct Notification {
    let operationID: GitOperationID
    let failure: GitFocusedRepoInlineFailure
  }

  var activeOperationID: GitOperationID?
  var notification: Notification?

  func reset() {
    activeOperationID = nil
    notification = nil
  }
}

@MainActor
extension GitFocusedRepoRuntimeModel {
  var stashInlineNotification: GitFocusedRepoInlineFailure? {
    _ = panelPresentationRevision
    return stashOperationState.notification?.failure
  }

  func invalidateStashOperationPresentationOwnership() {
    guard
      stashOperationState.activeOperationID != nil
        || stashOperationState.notification != nil
    else { return }
    stashOperationState.activeOperationID = nil
    stashOperationState.notification = nil
    invalidatePanelPresentation()
  }

  func beginStashOperation(_ operationID: GitOperationID) {
    stashOperationState.activeOperationID = operationID
    stashOperationState.notification = nil
    updateStashInlineFailure(nil)
    invalidatePanelPresentation()
  }

  func finishStashOperation(_ operationID: GitOperationID) {
    guard stashOperationState.activeOperationID == operationID else { return }
    stashOperationState.activeOperationID = nil
    invalidatePanelPresentation()
  }

  func publishStashFailure(
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    title: String,
    message: String
  ) {
    guard stashOperationState.activeOperationID == operationID else { return }
    updateStashInlineFailure(
      GitFocusedRepoInlineFailure(
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        message: title,
        recovery: message
      )
    )
  }

  func publishStashNotification(
    operationID: GitOperationID,
    actionID: ActionID,
    diagnosticCode: String,
    title: String,
    message: String
  ) {
    guard stashOperationState.activeOperationID == operationID else { return }
    stashOperationState.notification = .init(
      operationID: operationID,
      failure: GitFocusedRepoInlineFailure(
        actionID: actionID,
        diagnosticCode: diagnosticCode,
        message: title,
        recovery: message
      )
    )
    invalidatePanelPresentation()
  }
}
