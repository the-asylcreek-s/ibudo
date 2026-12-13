import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI

extension AppShellView {
  var sshProfileEditorPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.editor != nil
    } set: { isPresented in
      if !isPresented { sshProfilesPanelState.dismissEditor() }
    }
  }

  var sshInvalidProfileReviewPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.invalidProfileReview != nil
    } set: { isPresented in
      if !isPresented { sshProfilesPanelState.invalidProfileReview = nil }
    }
  }

  @ViewBuilder
  var sshProfileEditorSheet: some View {
    if let editor = sshProfilesPanelState.editor {
      SSHProfileEditorView(
        editor: editor,
        save: { request in _ = saveSSHProfile(request, editor: editor) },
        cancel: {
          sshProfilesPanelState.cancelEditor()
        },
        saveDisabled: sshProfilesPanelState.mutationPending
      )
      .confirmationDialog(
        sshProfilesPanelState.pendingCredentialSaveConfirmation?.prompt.title ?? "",
        isPresented: sshCredentialSaveConfirmationPresented,
        titleVisibility: .visible,
        presenting: sshProfilesPanelState.pendingCredentialSaveConfirmation
      ) { pending in
        Button("Confirm") { confirmPendingSSHCredentialSave(pending) }
        Button("Cancel", role: .cancel) {
          sshProfilesPanelState.cancelCredentialSaveConfirmation()
        }
      } message: { pending in
        Text(pending.prompt.message)
      }
      .id(ObjectIdentifier(editor))
      .sshProfileConfirmationDialog(
        state: sshProfilesPanelState,
        presentsForEditor: true,
        context: currentActionContext,
        dispatch: dispatchSSHAction,
        dispatchAsync: dispatchAsyncSSHAction
      )
    }
  }
  func saveSSHProfile(
    _ request: ActionRequest, editor: SSHProfileEditorState
  ) -> Task<Void, Never>? {
    if let credentialRequest = try? editor.credentialSaveRequest() {
      beginSSHCredentialSave(
        credentialRequest, currentDraft: editor.authorizationCurrentDraft,
        submission: editor.submission)
      return nil
    }
    return Task { @MainActor in
      try? await sshProfilesPanelState.dispatchAsync(
        request, context: currentActionContext(), using: dispatchAsyncSSHAction)
    }
  }

  var sshCredentialSaveConfirmationPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.pendingCredentialSaveConfirmation != nil
    } set: { isPresented in
      if !isPresented {
        sshProfilesPanelState.cancelCredentialSaveConfirmation()
      }
    }
  }

  func beginSSHCredentialSave(
    _ request: SSHProfileEditorCredentialSaveRequest,
    currentDraft: SSHProfileEditableDraft?,
    submission: SSHProfileEditorState.Submission
  ) {
    guard !sshProfilesPanelState.mutationPending else { return }
    switch authorizeSSHCredentialSave(request, currentDraft) {
    case .authorized(let authorized):
      Task {
        await sshProfilesPanelState.performCredentialSave(
          authorized,
          submission: submission,
          using: coordinateSSHCredentialSave)
      }
    case .requiresConfirmation(let prompt):
      sshProfilesPanelState.requireCredentialSaveConfirmation(
        snapshot: request.authorizationSnapshot,
        prompt: prompt,
        submission: submission)
    case .rejected:
      sshProfilesPanelState.editor?.failureMessage = "SSH profile save authorization failed."
    }
  }
  func confirmPendingSSHCredentialSave(
    _ pending: SSHCredentialSavePendingConfirmation
  ) {
    sshProfilesPanelState.pendingCredentialSaveConfirmation = nil
    guard let request = confirmSSHCredentialSave(pending.snapshot, pending.prompt.id) else {
      sshProfilesPanelState.editor?.failureMessage = "SSH profile save authorization failed."
      return
    }
    Task {
      await sshProfilesPanelState.performCredentialSave(
        request,
        submission: pending.submission,
        using: coordinateSSHCredentialSave)
    }
  }
  func deleteInvalidSSHProfile() {
    guard let review = sshProfilesPanelState.invalidProfileReview else { return }
    sshProfilesPanelState.invalidProfileReview = nil
    Task { @MainActor in
      try? await sshProfilesPanelState.dispatchAsync(
        SSHProfilesPanelActionRequests.deleteInvalid(
          profileID: review.profileID,
          token: review.deletionToken
        ),
        context: currentActionContext(),
        using: dispatchAsyncSSHAction
      )
    }
  }

  func matchingSSHProfile(
    for request: SSHProfileActionPresentationRequest
  ) -> SSHProfile? {
    let profileID: UUID?
    switch request {
    case .create, .recovery:
      profileID = nil
    case .edit(let id, _, _), .deleteOrReimport(let id, _):
      profileID = id
    }
    return sshProfilesProjection()?.validRows.first { $0.profile.id == profileID }?.profile
  }
}
