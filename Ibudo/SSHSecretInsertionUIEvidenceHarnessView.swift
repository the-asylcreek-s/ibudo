import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
enum SSHSecretInsertionUIEvidenceHarness {
  static let environmentKey = "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE"
  static let outcomeEnvironmentKey = "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_OUTCOME"
  static let keymapEnvironmentKey = "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_KEYMAP"

  #if DEBUG
    private static var profile: SSHProfile?
    private static var didActivate = false
    private static let credentialID = SSHCredentialID(
      UUID(uuidString: "e448e705-4bb4-4fce-af95-d246c88800a1")!)
    private static let privateKeyCredentialID = SSHCredentialID(
      UUID(uuidString: "ec3bcf33-1099-4f84-8afd-f871fe0c1a31")!)

    static var isEnabled: Bool {
      let environment = ProcessInfo.processInfo.environment
      return environment[environmentKey] == "1"
        && environment["IBUDO_SSH_CREDENTIAL_PROTECTED_ADD"] == "1"
        && environment["IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT"] != nil
    }

    static func prepareStorage(database: AppDatabase) throws {
      guard isEnabled, profile == nil else { return }
      let credentialStore = SSHCredentialStore(database: database)
      try credentialStore.recordPendingDeletion(credentialID: credentialID)
      try credentialStore.recordPendingDeletion(credentialID: privateKeyCredentialID)
      let result = try credentialStore.createProfile(
        draft: try SSHProfileEditableDraft(
          displayName: "SSH Secret Insertion Production Evidence",
          address: "host-sentinel-ssh-secret-insertion.invalid",
          username: "username-sentinel-ssh-secret-insertion"),
        links: [
          SSHCredentialLinkWrite(
            purpose: .loginPassword,
            credentialID: credentialID),
          SSHCredentialLinkWrite(
            purpose: .privateKeyPassphrase,
            credentialID: privateKeyCredentialID),
          SSHCredentialLinkWrite(
            purpose: .administratorPassword,
            credentialID: credentialID),
        ])
      guard case .succeeded(let created) = result else {
        throw SSHSecretInsertionUIEvidenceFailure.profileSetupFailed
      }
      profile = created.profile
    }

    static func configuration(
      _ base: ConfigurationBootstrapResult?
    ) -> ConfigurationBootstrapResult? {
      guard isEnabled,
        ProcessInfo.processInfo.environment[keymapEnvironmentKey] == "1",
        let base
      else { return base }
      return ConfigurationBootstrapResult(
        config: base.config,
        configSourcePresence: base.configSourcePresence,
        keymap: IbudoKeymap(
          bindingEntries: base.keymap.bindingEntries + [
            .regular(
              KeymapBinding(
                context: .terminalPane,
                shortcut: Shortcut("ctrl-option-i"),
                value: .action(
                  SSHSecretInsertionActionID.loginPassword,
                  payload: [:])))
          ]),
        paths: base.paths,
        createdFiles: base.createdFiles,
        configState: base.configState,
        keymapState: base.keymapState,
        diagnostics: base.diagnostics)
    }

    static func retrieval(
      live: @escaping SSHSecretInsertionCoordinator.Retrieval
    ) -> SSHSecretInsertionCoordinator.Retrieval {
      guard isEnabled else { return live }
      let outcome = ProcessInfo.processInfo.environment[outcomeEnvironmentKey] ?? "success"
      let expectedCredentialIDs = [credentialID, privateKeyCredentialID]
      return { credentialID in
        guard expectedCredentialIDs.contains(credentialID) else { return .failure(.itemMissing) }
        if outcome == "delayed_success" {
          Thread.sleep(forTimeInterval: 2)
        }
        switch outcome {
        case "unavailable": return .success(Data())
        case "cancelled": return .failure(.cancelled)
        case "denied": return .failure(.authenticationDenied)
        case "missing": return .failure(.itemMissing)
        case "locked": return .failure(.lockedOrUnavailable)
        default: return .success(Data("secret-sentinel-ssh-secret-insertion-evidence".utf8))
        }
      }
    }

    static func terminalAdapter() -> SSHSecretInsertionEvidenceTerminalRuntimeAdapter? {
      guard isEnabled else { return nil }
      let outcome = ProcessInfo.processInfo.environment[outcomeEnvironmentKey]
      let delivery: SSHSecretDeliveryResult
      switch outcome {
      case "delivery_failed": delivery = .failedBeforeDelivery
      case "delivery_partial": delivery = .failedMayBePartial
      default: delivery = .delivered
      }
      return SSHSecretInsertionEvidenceTerminalRuntimeAdapter(deliveryResult: delivery)
    }

    static func activate(runtime: IbudoRuntime, window: NSWindow) {
      guard isEnabled, !didActivate, let profile else { return }
      didActivate = true
      Task { @MainActor in
        _ = try? await runtime.actionDispatcher.dispatchAsync(
          ActionRequest(
            id: "ssh.connect_profile",
            payload: ["profile_id": .string(profile.id.uuidString)]),
          context: runtime.currentActionContext(focusedWindowID: "main-window"))
        for _ in 0..<100 {
          if let pane = runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first(where: {
            guard
              case .profile(let profileID, _, _) =
                $0.sshTerminalContext?.launchIdentity
            else { return false }
            return profileID == profile.id
          }) {
            runtime.terminalRuntimeRegistry.bindMainWindow(window)
            _ = runtime.focusPaneKeyboardOwner(
              pane.id,
              context: runtime.currentActionContext(focusedWindowID: "main-window"),
              reason: .paneFocusAction)
            if runtime.terminalRuntimeRegistry.isFocusRealized(pane.id, in: window) {
              runtime.commandPaletteController.open(
                context: runtime.currentActionContext(focusedWindowID: "main-window"))
              runtime.commandPaletteController.updateQuery("Insert SSH")
              return
            }
          }
          try? await Task.sleep(for: .milliseconds(50))
        }
      }
    }
  #else
    static var isEnabled: Bool { false }
  #endif
}

#if DEBUG
  private enum SSHSecretInsertionUIEvidenceFailure: Error {
    case profileSetupFailed
  }
#endif
