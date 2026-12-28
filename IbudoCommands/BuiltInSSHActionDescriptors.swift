import Foundation
import IbudoCore

extension BuiltInActions {
  private static let sshConnectProfilePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string, required: false),
    "cwd": ActionPayloadField(.string, required: false),
  ])

  private static let sshProfileDraftPayloadSchema = ActionPayloadSchema(fields: [
    "draft": ActionPayloadField(.string)
  ])

  private static let sshProfileIDPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string)
  ])

  private static let sshProfileUpdatePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "draft": ActionPayloadField(.string),
  ])

  private static let sshProfileRecoveryPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "recovery_token": ActionPayloadField(.string),
    "draft": ActionPayloadField(.string),
  ])

  private static let sshProfileRevisionPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
  ])

  private static let sshProfileDeletePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string, required: false),
    "invalid_row_token": ActionPayloadField(.string, required: false),
  ])

  private static let sshProfileFavoritePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "is_favorite": ActionPayloadField(.bool),
  ])

  private static let sshCredentialDeletePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "purpose": ActionPayloadField(.string),
  ])

  static func sshDescriptors(actions: SSHActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "ssh.upload_files",
        title: "Copy Files…",
        keywords: ["upload"],
        category: .ssh,
        context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: [
          "pane_id": ActionPayloadField(.string, required: false),
          "profile_id": ActionPayloadField(.string, required: false),
          "destination": ActionPayloadField(.string, required: false),
        ]),
        availability: actions.uploadFilesAvailability,
        handler: actions.uploadFiles
      ),
      descriptor(
        id: "ssh.reconnect_pane",
        title: "Reconnect SSH Pane",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.reconnectPaneAvailability,
        asyncHandler: actions.reconnectPane
      ),
      descriptor(
        id: "ssh.retry_remote_helper",
        title: "Retry Remote Helper",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.retryRemoteHelperAvailability,
        handler: actions.retryRemoteHelper
      ),
      descriptor(
        id: "ssh.open_create_profile_modal",
        title: "Create SSH Profile",
        category: .ssh,
        context: .workspace,
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.openCreateProfile
      ),
      descriptor(
        id: "ssh.create_profile",
        title: "Save SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileDraftPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.createProfile
      ),
      descriptor(
        id: "ssh.edit_profile",
        title: "Edit SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileIDPayloadSchema,
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.editProfile
      ),
      descriptor(
        id: "ssh.update_profile",
        title: "Update SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileUpdatePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.updateProfile
      ),
      descriptor(
        id: "ssh.recover_profile",
        title: "Recover SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileRecoveryPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.recoverProfile
      ),
      descriptor(
        id: "ssh.duplicate_profile",
        title: "Duplicate SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileRevisionPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.duplicateProfile
      ),
      descriptor(
        id: "ssh.delete_profile",
        title: "Delete SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileDeletePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.deleteProfile
      ),
      descriptor(
        id: "ssh.delete_profile_credential",
        title: "Delete Saved SSH Credential",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshCredentialDeletePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.deleteCredential
      ),
      descriptor(
        id: SSHSecretInsertionActionID.loginPassword,
        title: "Insert SSH Login Password",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.loginPasswordAvailability,
        asyncHandler: actions.secretInsertionActions.insertLoginPassword
      ),
      descriptor(
        id: SSHSecretInsertionActionID.privateKeyPassphrase,
        title: "Insert SSH Key Passphrase",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.keyPassphraseAvailability,
        asyncHandler: actions.secretInsertionActions.insertKeyPassphrase
      ),
      descriptor(
        id: SSHSecretInsertionActionID.administratorPassword,
        title: "Insert SSH Administrator Password",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.administratorPasswordAvailability,
        asyncHandler: actions.secretInsertionActions.insertAdministratorPassword
      ),
      descriptor(
        id: "ssh.set_profile_favorite",
        title: "Set SSH Profile Favorite",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileFavoritePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.setProfileFavorite
      ),
      descriptor(
        id: "ssh.import_openssh_config",
        title: "Import OpenSSH Config",
        category: .ssh,
        context: .workspace,
        availability: actions.importOpenSSHConfigAvailability,
        handler: { request, context, _ in actions.importOpenSSHConfig(request, context) }
      ),
      descriptor(
        id: "ssh.import_openssh_config.preview", title: "Preview OpenSSH Import",
        category: .ssh, context: .workspace,
        availability: { _, _ in sshRuntimeAvailability(actions.previewOpenSSHImport) },
        asyncHandler: actions.previewOpenSSHImport
      ),
      descriptor(
        id: "ssh.import_openssh_config.apply", title: "Apply OpenSSH Import",
        category: .ssh, context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: ["preview_token": .init(.string)]),
        sideEffects: [.mutatesExternalState],
        availability: { _, _ in sshRuntimeAvailability(actions.applyOpenSSHImport) },
        asyncHandler: actions.applyOpenSSHImport
      ),
      transferStartDescriptor(
        id: "transfer.start", title: "Start File Transfer", replaces: false, handler: actions.startTransfer),
      transferStartDescriptor(
        id: "transfer.start_replace", title: "Start File Transfer and Replace Existing Files",
        replaces: true, handler: actions.startTransfer),
      descriptor(
        id: "transfer.cancel", title: "Cancel File Transfer", category: .ssh, context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: ["transfer_id": .init(.string)]),
        sideEffects: [.mutatesSession],
        availability: { _, _ in sshRuntimeAvailability(actions.cancelTransfer) },
        asyncHandler: actions.cancelTransfer
      ),
      descriptor(
        id: "transfer.status", title: "File Transfer Status", category: .ssh, context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: ["transfer_id": .init(.string)]),
        availability: { _, _ in sshRuntimeAvailability(actions.transferStatus) },
        asyncHandler: actions.transferStatus
      ),
      descriptor(
        id: "ssh.connect_profile",
        title: "Connect SSH Profile",
        category: .ssh,
        context: .workspaceTab,
        payloadSchema: sshConnectProfilePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.connectProfileAvailability,
        asyncHandler: actions.connectProfileAsync,
        handler: { request, context, _ in actions.connectProfile(request, context) }
      ),
    ]
  }
  private static func transferStartDescriptor(
    id: ActionID, title: String, replaces: Bool, handler: AsyncActionHandler?
  ) -> ActionDescriptor {
    descriptor(
      id: id, title: title, category: .ssh, context: .workspaceTab,
      payloadSchema: ActionPayloadSchema(fields: [
        "pane_id": .init(.string, required: false), "source_paths": .init(.string),
        "destination": .init(.string), "collision_policy": .init(.string),
      ]),
      sideEffects: [.mutatesExternalState], requiresConfirmation: replaces,
      availability: { _, _ in sshRuntimeAvailability(handler) }, asyncHandler: handler
    )
  }

  private static func sshRuntimeAvailability(_ handler: AsyncActionHandler?) -> ActionAvailability {
    handler == nil
      ? .unavailable(ActionUnavailable(
        reason: "SSH runtime is unavailable.", diagnosticCode: "missing_ssh_runtime"))
      : .available
  }

}
