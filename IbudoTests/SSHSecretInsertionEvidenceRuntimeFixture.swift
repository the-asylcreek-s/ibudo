import AppKit
import Foundation
import GRDB
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime

@testable import IbudoDebug
@testable import IbudoStorage

@MainActor
final class SSHSecretInsertionEvidenceRuntimeFixture {
  private static var hostedWindows: [NSWindow] = []

  let root: URL
  let databaseURL: URL
  let traceURL: URL
  let database: AppDatabase
  let profile: SSHProfile
  let credentialID: SSHCredentialID
  let privateKeyCredentialID = SSHCredentialID(
    UUID(uuidString: "ee964163-aae8-4892-9561-8b7a2a71637b")!)
  let runtime: IbudoRuntime

  private let owner: SSHCredentialOwnerFixture
  private let profileRuntime: SSHProfileRuntimeStore
  private let traceWriter: RuntimeTraceFileWriter

  init(
    root: URL,
    adapter: TerminalRuntimeAdapter,
    credentialID: SSHCredentialID,
    retrieve: @escaping SSHSecretInsertionCoordinator.Retrieval,
    diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink = { _ in },
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) async throws {
    self.root = root
    databaseURL = root.appendingPathComponent("server.sqlite")
    traceURL = root.appendingPathComponent("runtime.trace.ndjson")
    let bootstrap = try DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL)
    ).bootstrap()
    database = bootstrap.database
    let journalMode = try await database.queue.writeWithoutTransaction { db in
      let mode = try String.fetchOne(db, sql: "PRAGMA journal_mode=WAL")
      try db.execute(sql: "PRAGMA wal_autocheckpoint=0")
      return mode
    }
    guard journalMode == "wal" else {
      throw SSHSecretInsertionEvidenceRuntimeFailure.walSetupFailed
    }
    self.credentialID = credentialID
    let owner = try await SSHCredentialOwnerFixture(bootstrap)
    self.owner = owner
    do {
      try await owner.service.recordPendingDeletion(credentialID)
      try await owner.service.recordPendingDeletion(privateKeyCredentialID)
      let draft = try SSHProfileEditableDraft(
        displayName: "profile-name-sentinel-ssh-secret-insertion",
        address: "host-sentinel-ssh-secret-insertion.invalid",
        username: "username-sentinel-ssh-secret-insertion")
      let outcome = try await owner.service.commit(.create(draft), links: [
        SSHCredentialLinkMutation(purpose: .loginPassword, credentialID: credentialID),
        SSHCredentialLinkMutation(purpose: .privateKeyPassphrase, credentialID: privateKeyCredentialID),
        SSHCredentialLinkMutation(purpose: .administratorPassword, credentialID: credentialID),
      ])
      guard case .committed(let created?, _) = outcome else {
        throw SSHSecretInsertionEvidenceRuntimeFailure.profileSetupFailed
      }
      profile = created
    } catch {
      owner.stop()
      throw error
    }
    let profileService = owner.profiles
    profileRuntime = SSHProfileRuntimeStore(loadProfiles: { try await profileService.profiles().value })
    traceWriter = RuntimeTraceFileWriter(traceURL: traceURL)
    let traceRecorder = RuntimeTraceRecorder(writer: traceWriter)
    let activityStore = ActivityEventStore(database: database)
    runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(root: root),
      database: database,
      runtimeTraceRecorder: traceRecorder,
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      pasteboardCopyResult: { _ in false },
      sshProfileSearchRuntime: profileRuntime,
      sshCurrentProfileRead: profileService.profile(id:),
      readLocalSSHCredentialProfile: owner.service.profile(id:),
      sshCredentialRetrieve: retrieve,
      sshSecretInsertionDiagnostics: diagnostics,
      recorder: recorder,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil })
  }

  func flushTrace() {
    traceWriter.flushForTesting()
  }

  func connectProfile() async throws -> PaneContentID {
    await profileRuntime.waitForPendingLoadForTesting()
    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "ssh.connect_profile",
        payload: ["profile_id": .string(profile.id.uuidString)]),
      context: runtime.currentActionContext(focusedWindowID: "main-window"))
    guard case .succeeded = result,
      let pane = runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first(where: {
        guard case .profile(let profileID, _, _) = $0.sshTerminalContext?.launchIdentity else {
          return false
        }
        return profileID == profile.id
      })
    else {
      throw SSHSecretInsertionEvidenceRuntimeFailure.profileConnectFailed
    }
    return pane.id
  }

  func attachAndFocus(
    paneID: PaneContentID,
    window: NSWindow
  ) async throws {
    window.contentView = runtime.terminalRuntimeRegistry.hostView(for: paneID)
    window.makeKeyAndOrderFront(nil)
    NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
    runtime.terminalRuntimeRegistry.bindMainWindow(window)
    runtime.terminalRuntimeRegistry.resize(
      paneID,
      to: window.contentView?.bounds.size ?? CGSize(width: 800, height: 500),
      scale: 2)
    for _ in 0..<200 {
      window.makeKey()
      let context = runtime.currentActionContext(focusedWindowID: "main-window")
      _ = runtime.focusPaneKeyboardOwner(
        paneID,
        context: context,
        reason: .paneFocusAction)
      if NSApp.isActive,
        NSApp.keyWindow === window,
        runtime.terminalRuntimeRegistry.isFocusRealized(paneID, in: window),
        runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: paneID)?.state == .running
      {
        await waitForRemoteCapabilityStartup(paneID: paneID)
        let actionContext = runtime.currentActionContext(focusedWindowID: "main-window")
        AppShellRouteContextProvider.actionContextForWindow = { candidate in
          candidate === window
            ? actionContext
            : nil
        }
        window.makeMain()
        window.makeKey()
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHSecretInsertionEvidenceRuntimeFailure.focusSetupFailed
  }

  private func waitForRemoteCapabilityStartup(paneID: PaneContentID) async {
    for _ in 0..<200 {
      switch runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.state {
      case .ready, .degraded, .unavailable:
        return
      default:
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
  }

  func close(retaining window: NSWindow) async {
    owner.stop()
    window.contentView = nil
    if window.isKeyWindow {
      NSApp.windows.first { $0 !== window && $0.canBecomeKey }?.makeKey()
    }
    Self.hostedWindows.append(window)
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }
    // A live SSH pane makes quit require confirmation; the default shows a modal NSAlert.
    _ = await runtime.applicationWillTerminate(confirmQuit: { true }).value
    try? database.close()
  }

  private static func configuration(root: URL) -> ConfigurationBootstrapResult {
    ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("ctrl-option-i"),
          value: .action(SSHSecretInsertionActionID.loginPassword, payload: [:])),
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("ctrl-option-k"),
          value: .action(SSHSecretInsertionActionID.privateKeyPassphrase, payload: [:])),
      ]),
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: [])
  }
}

enum SSHSecretInsertionEvidenceRuntimeFailure: Error {
  case walSetupFailed
  case profileSetupFailed
  case profileConnectFailed
  case focusSetupFailed
}
