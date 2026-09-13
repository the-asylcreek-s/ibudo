import AppKit
import GRDB
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class SSHRemoteCWDRuntimeIntegrationTests: XCTestCase {
  func testManualAndProfileRuntimeCompositionProjectsOnlyTrustedRemoteCWD() throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "Production",
      address: "profile.example.com",
      username: "deploy",
      port: 22
    ).makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let identities: [SSHPaneLaunchIdentity] = [
      .manual(SSHHostIntent(rawHost: "manual.example.com")),
      try SSHPaneLaunchIdentity(profile: profile),
    ]

    for (index, identity) in identities.enumerated() {
      let runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: nil,
        database: try StorageTestFixture.migratedDatabase(),
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        workspaceTabIDGenerator: .deterministic(prefix: "tab"),
        workspaceIDGenerator: .deterministic(prefix: "workspace"),
        localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
      )
      let store = runtime.selectedWorkspaceTabStore
      let tab = try XCTUnwrap(store.selectedTab)
      let original = try XCTUnwrap(tab.paneContents.first)
      let title = "preserved-title-\(index)"
      let pane = PaneContentRecord(
        id: original.id,
        displayIndex: original.displayIndex,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          launchIdentity: identity,
          requestedRemoteCWD: RemoteLocation(
            authority: identity.displayLabel,
            path: "/requested",
            trust: .requested
          ),
          processState: .running,
          titleMetadata: TerminalTitleMetadata(programTitle: title)
        ),
        fallbackTitle: identity.displayLabel
      )
      _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
      let authority = remoteCWDAuthority(identity: identity, paneID: pane.id)
      runtime.terminalRuntimeRegistry.sshRemoteCWDBindings[pane.id] = authority.binding
      runtime.terminalRuntimeRegistry.sshRemoteCapabilityGenerations[pane.id] =
        authority.generation
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshots[pane.id] = authority.ready
      runtime.terminalRuntimeRegistry.applySSHRemoteCWDSnapshot(
        authority.transition(path: "/srv/current", revision: 1),
        paneContentID: pane.id,
        binding: authority.binding,
        generation: authority.generation
      )

      let context = runtime.currentActionContext(focusedWindowID: "window")
      let selected = try XCTUnwrap(context.selectedPane)
      XCTAssertNil(selected.localCWD)
      XCTAssertEqual(selected.remoteCWD, "/srv/current")
      XCTAssertEqual(selected.title, title)
      XCTAssertEqual(selected.resolvedTerminalContext?.localCWD, nil)
      XCTAssertEqual(selected.resolvedTerminalContext?.cwdSource, .sshRemote)
      XCTAssertEqual(
        selected.resolvedTerminalContext?.capabilities,
        [.reportRemoteCWD, .describeRemoteLocation]
      )

      runtime.terminalRuntimeRegistry.applySSHRemoteCWDSnapshot(
        authority.transition(path: "/stale", revision: 1),
        paneContentID: pane.id,
        binding: authority.binding,
        generation: authority.generation
      )
      XCTAssertEqual(
        runtime.currentActionContext(focusedWindowID: "window").selectedPane?.remoteCWD,
        "/srv/current"
      )
      runtime.terminalRuntimeRegistry.applySSHRemoteCWDSnapshot(
        authority.transition(path: nil, revision: 2),
        paneContentID: pane.id,
        binding: authority.binding,
        generation: authority.generation
      )
      let unavailable = runtime.currentActionContext(focusedWindowID: "window")
      XCTAssertNil(unavailable.selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)
      XCTAssertEqual(unavailable.selectedPane?.resolvedTerminalContext?.remoteCWD?.trust, .requested)
      XCTAssertEqual(unavailable.selectedPane?.resolvedTerminalContext?.capabilities, [])
      XCTAssertEqual(unavailable.selectedPane?.title, title)
    }
  }

  func testRuntimeLifecycleClearsCWDAndRejectsLateAuthority() async throws {
    let capabilityRuntime = RemoteCWDCapabilityRuntimeDouble()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in RemoteCWDTerminalAdapterDouble() },
      sshRemoteCapabilityRuntimeFactory: { capabilityRuntime },
      workspaceIDGenerator: .deterministic(prefix: "workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    runtime.terminalRuntimeRegistry.destroy(original.id)
    let requestedPath = "/requested"
    let title = "independent-title"
    let firstIdentity = SSHPaneLaunchIdentity.manual(SSHHostIntent(rawHost: "first.example"))
    let pane = PaneContentRecord(
      id: original.id,
      displayIndex: original.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: firstIdentity,
        requestedRemoteCWD: RemoteLocation(
          authority: "first.example", path: requestedPath, trust: .requested),
        processState: .running,
        titleMetadata: TerminalTitleMetadata(programTitle: title)
      ),
      fallbackTitle: "first"
    )
    _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
    runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
    let first = try XCTUnwrap(capabilityRuntime.starts.first)
    capabilityRuntime.publishReady(first)
    capabilityRuntime.publishCWD(first, path: "/first", revision: 1)
    await waitForRemoteCWD("/first", paneID: pane.id, runtime: runtime)

    let retry = ActionRequest(id: "ssh.retry_remote_helper")
    let capturedContext = runtime.currentActionContext()
    let process = runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: pane.id)
    XCTAssertFalse(runtime.actionDispatcher.canDispatch(retry, context: capturedContext))
    XCTAssertFalse(runtime.fileTreePanelPresentation(tabID: tab.id).remoteHelperRetryAvailable)
    capabilityRuntime.publishDegraded(first)
    await waitForRemoteCWD(nil, paneID: pane.id, runtime: runtime)
    XCTAssertEqual(capabilityRuntime.starts.count, 1)
    XCTAssertTrue(runtime.actionDispatcher.canDispatch(retry, context: capturedContext))
    XCTAssertTrue(runtime.fileTreePanelPresentation(tabID: tab.id).remoteHelperRetryAvailable)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(retry, context: capturedContext),
      .succeeded(ActionDispatchReceipt(actionID: retry.id))
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: pane.id), process)
    XCTAssertEqual(capabilityRuntime.starts.count, 2)
    XCTAssertFalse(runtime.actionDispatcher.canDispatch(retry, context: capturedContext))
    XCTAssertFalse(runtime.fileTreePanelPresentation(tabID: tab.id).remoteHelperRetryAvailable)
    XCTAssertNil(runtime.currentActionContext().selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)
    let replacement = try XCTUnwrap(capabilityRuntime.starts.last)
    capabilityRuntime.publishCWD(first, path: "/late-first", revision: 2)
    await Task.yield()
    XCTAssertNil(runtime.currentActionContext().selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)

    capabilityRuntime.publishReady(replacement)
    capabilityRuntime.publishCWD(replacement, path: "/replacement", revision: 1)
    await waitForRemoteCWD("/replacement", paneID: pane.id, runtime: runtime)
    XCTAssertFalse(runtime.fileTreePanelPresentation(tabID: tab.id).remoteHelperRetryAvailable)
    capabilityRuntime.publishDegraded(replacement)
    await waitForRemoteCWD(nil, paneID: pane.id, runtime: runtime)
    assertUnavailablePane(runtime, requestedPath: requestedPath, title: title)

    runtime.terminalRuntimeRegistry.destroy(pane.id)
    XCTAssertNil(runtime.currentActionContext().selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)
    XCTAssertFalse(runtime.actionDispatcher.canDispatch(retry, context: capturedContext))
    if case .unavailable = runtime.actionDispatcher.dispatch(retry, context: capturedContext) {
    } else {
      XCTFail("A closed SSH process must reject a captured retry")
    }
    XCTAssertEqual(capabilityRuntime.starts.count, 2)
    capabilityRuntime.publishCWD(replacement, path: "/late-replacement", revision: 2)
    await Task.yield()
    XCTAssertNil(runtime.currentActionContext().selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)

    let secondIdentity = SSHPaneLaunchIdentity.manual(SSHHostIntent(rawHost: "second.example"))
    let replacementPane = PaneContentRecord(
      id: pane.id,
      displayIndex: pane.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: secondIdentity,
        requestedRemoteCWD: RemoteLocation(
          authority: "second.example", path: requestedPath, trust: .requested),
        processState: .running,
        titleMetadata: TerminalTitleMetadata(programTitle: title)
      ),
      fallbackTitle: "second"
    )
    _ = store.replacePaneContent(pane.id, with: replacementPane, in: tab.id)
    runtime.terminalRuntimeBootstrap.prepare(replacementPane, in: tab.id)
    let second = try XCTUnwrap(capabilityRuntime.starts.last)
    XCTAssertNotEqual(second.processGeneration, first.processGeneration)
    XCTAssertNotEqual(second.generation, first.generation)
    XCTAssertNotEqual(second.channel.environmentValue, first.channel.environmentValue)
    capabilityRuntime.publishReady(second)
    capabilityRuntime.publishCWD(second, path: "/second", revision: 1)
    await waitForRemoteCWD("/second", paneID: pane.id, runtime: runtime)
    XCTAssertTrue(
      runtime.terminalRuntimeRegistry.recordSSHProcessExit(
        pane.id,
        report: TerminalProcessExitReport(
          status: .exited(code: 0),
          runtimeDurationNanos: 1,
          source: .runtimeStatusOnly
        )
      )
    )
    XCTAssertNil(runtime.currentActionContext().selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)
    assertUnavailablePane(runtime, requestedPath: requestedPath, title: title)
  }

  private func waitForRemoteCWD(
    _ expected: String?,
    paneID: PaneContentID,
    runtime: IbudoRuntime
  ) async {
    for _ in 0..<40 {
      if runtime.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: paneID)?.location.path
        == expected
      {
        return
      }
      await Task.yield()
    }
  }

  private func assertUnavailablePane(
    _ runtime: IbudoRuntime,
    requestedPath: String,
    title: String
  ) {
    let context = runtime.currentActionContext()
    XCTAssertNil(context.selectedPane?.resolvedTerminalContext?.ssh.remoteCWD)
    XCTAssertEqual(context.selectedPane?.remoteCWD, requestedPath)
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.remoteCWD?.trust, .requested)
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.cwdSource, .requested)
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.capabilities, [])
    XCTAssertNil(context.selectedPane?.localCWD)
    XCTAssertEqual(context.selectedPane?.title, title)
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.first?
        .sshTerminalContext?.requestedRemoteCWD?.path,
      requestedPath
    )
  }

  func testLiveRemoteCWDAndAuthorityNeverEnterSessionJSONOrSQLite() throws {
    let privateSentinels = [
      "SSH_CWD_REPORTED_PATH_SENTINEL",
      "SSH_CWD_CHANNEL_SENTINEL",
      "SSH_CWD_LOCATOR_SENTINEL",
      "SSH_CWD_REPORTER_SENTINEL",
      "SSH_CWD_SEQUENCE_SENTINEL",
      "SSH_CWD_PROCESS_SENTINEL",
      "SSH_CWD_CAPABILITY_SENTINEL",
      "SSH_CWD_SESSION_SENTINEL",
      "SSH_CWD_INGRESS_SENTINEL",
      "SSH_CWD_HELPER_SENTINEL",
      "SSH_CWD_AVAILABILITY_SENTINEL",
      "SSH_CWD_VALIDATION_SENTINEL",
      "SSH_CWD_FRAME_SENTINEL",
      "SSH_CWD_PAYLOAD_SENTINEL",
    ]
    let workspaceStore = WorkspaceStore(defaultTerminalCWD: "/local")
    let tabStore = workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(tabStore.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let requested = "/requested/startup"
    let excludedAuthority = privateSentinels.joined(separator: "/")
    let context = SSHTerminalPaneContext(
      hostIntent: SSHHostIntent(rawHost: "example.com"),
      requestedRemoteCWD: RemoteLocation(
        authority: "example.com", path: requested, trust: .requested),
      reportedRemoteCWD: RemoteLocation(
        authority: excludedAuthority, path: "/\(excludedAuthority)", trust: .reported),
      remoteCapabilitySessionID: excludedAuthority,
      remoteCapabilityState: .ready,
      processState: .running,
      titleMetadata: TerminalTitleMetadata(programTitle: "static-title")
    )
    let pane = PaneContentRecord(
      id: original.id,
      displayIndex: original.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: context,
      fallbackTitle: "ssh example.com"
    )
    _ = tabStore.replacePaneContent(original.id, with: pane, in: tab.id)

    let snapshot = try SessionSnapshotProjection().snapshot(
      from: workspaceStore,
      selectedWindowID: "window",
      now: Date(timeIntervalSince1970: 1)
    )
    let generatedJSON = snapshot.paneTabs.map(\.payload).joined()
    for sentinel in privateSentinels {
      XCTAssertFalse(generatedJSON.contains(sentinel), sentinel)
    }
    let databaseDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: databaseDirectory, withIntermediateDirectories: true)
    let databaseURL = databaseDirectory.appendingPathComponent("session.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    var databaseIsOpen = true
    defer {
      if databaseIsOpen { try? database.close() }
      try? FileManager.default.removeItem(at: databaseDirectory)
    }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    try SessionStore(database: database).replaceCurrentSession(
      snapshot,
      updatedAt: snapshot.updatedAt
    )
    let sqliteRows = try SessionStore(database: database).currentSessionRows()
    let sqliteText =
      String(describing: sqliteRows)
      + sqliteRows.paneTabs.map(\.payload).joined()
    for sentinel in privateSentinels {
      XCTAssertFalse(sqliteText.contains(sentinel), sentinel)
    }
    let databaseFiles = [databaseURL, URL(filePath: databaseURL.path + "-wal")]
    let beforeCheckpoint = databaseFiles.compactMap { try? Data(contentsOf: $0) }
    try database.close()
    databaseIsOpen = false
    _ = try DatabaseQueue(path: databaseURL.path).writeWithoutTransaction { db in
      try Row.fetchAll(db, sql: "PRAGMA wal_checkpoint(FULL)")
    }
    let afterCheckpoint = databaseFiles.compactMap { try? Data(contentsOf: $0) }
    let physicalSQLiteText = String(
      decoding: (beforeCheckpoint + afterCheckpoint).reduce(into: Data()) {
        $0.append($1)
      },
      as: UTF8.self
    )
    for sentinel in privateSentinels {
      XCTAssertFalse(physicalSQLiteText.contains(sentinel), sentinel)
    }

    let restored = try SessionRestorePlanner(defaultTerminalCWD: "/local").plan(
      from: sqliteRows,
      restoreOnStartup: .lastSession
    )
    let restoredContext = try XCTUnwrap(
      restored.workspaces.first?.tabs.first?.paneContents.first?.sshTerminalContext
    )
    XCTAssertEqual(restoredContext.requestedRemoteCWD?.path, requested)
    XCTAssertNil(restoredContext.reportedRemoteCWD)
    XCTAssertEqual(restoredContext.processState, .notStarted)
    XCTAssertEqual(restoredContext.remoteCapabilityState, .notStarted)
    XCTAssertNil(restoredContext.remoteCapabilitySessionID)
  }

  func testSetupDocumentationHasExactGuardedContractAndProductionDoesNotMutateConfig() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let documentation = try String(
      contentsOf: root.appendingPathComponent("docs/ssh-remote-cwd-setup.md"),
      encoding: .utf8
    )
    XCTAssertTrue(documentation.contains("AcceptEnv IBUDO_REMOTE_CWD_CHANNEL"))
    XCTAssertTrue(
      documentation.contains(
        #"[ -r "$HOME/.ibudo/shell-integration/ibudo.bash" ] && . "$HOME/.ibudo/shell-integration/ibudo.bash""#
      ))
    XCTAssertTrue(
      documentation.contains(
        #"[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] && . "$HOME/.ibudo/shell-integration/ibudo.zsh""#
      ))
    XCTAssertTrue(documentation.contains("Users own these configuration edits"))
    XCTAssertTrue(documentation.contains("Ibudo never edits"))
    XCTAssertTrue(documentation.contains("leaves trusted remote cwd context unavailable"))

    let setupGuideSources = Set([
      "SSHRemoteCWDSetupGuide.swift",
      "SSHRemoteCWDSetupGuideView.swift",
    ])
    let productionRoots = try FileManager.default.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey]
    ).filter { url in
      let name = url.lastPathComponent
      return (name.hasPrefix("Ibudo") && name != "IbudoTests" && name != "Ibudo.xcodeproj")
        || name == "RemoteHelpers"
    }
    for productionRoot in productionRoots {
      let enumerator = try XCTUnwrap(
        FileManager.default.enumerator(
          at: productionRoot,
          includingPropertiesForKeys: [.isRegularFileKey]
        )
      )
      for case let sourceURL as URL in enumerator
      where !sourceURL.pathComponents.contains(where: {
        [".build", ".svelte-kit", "node_modules", "DerivedSources"].contains($0)
      }) {
        guard try sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { continue }
        let sourceExtensions = Set(["swift", "go", "sh", "bash", "zsh", "rb"])
        let extensionMatches = sourceExtensions.contains(sourceURL.pathExtension)
        guard !setupGuideSources.contains(sourceURL.lastPathComponent) else { continue }
        let prefix = try Data(contentsOf: sourceURL, options: .mappedIfSafe).prefix(128)
        let shebang = String(decoding: prefix, as: UTF8.self)
        guard extensionMatches || shebang.hasPrefix("#!") else { continue }
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        for userOwnedPath in [".bashrc", ".zshrc", "sshd_config"] {
          XCTAssertFalse(source.contains(userOwnedPath), "\(sourceURL.path): \(userOwnedPath)")
        }
      }
    }
  }

  func testRemoteCWDTraceAllowsOnlyTypedPathFreeFactsAndCreatesNoActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let activityStore = ActivityEventStore(database: database)
    let lines = RemoteCWDTraceLines()
    let privateSentinel = "SSH_REMOTE_CWD_PRIVATE_SENTINEL"
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.remote_cwd_operation",
      workspaceTabID: "workspace",
      paneContentID: "pane",
      requestedCWD: privateSentinel,
      reportedCWD: privateSentinel,
      effectiveCWD: privateSentinel,
      state: .running,
      configFingerprint: privateSentinel,
      configLayerNames: [privateSentinel],
      metadataAttributes: [
        "ssh_remote_cwd_operation": "report_transition",
        "ssh_remote_cwd_result": "available",
        "ssh_remote_cwd_shell": "zsh",
        "diagnostic.code": "accepted",
        "ssh_remote_cwd_count": "1",
        "ssh_remote_cwd_duration_ms": "42",
        "payload": privateSentinel,
      ]
    )

    TerminalRuntimeBootstrap.recordTraceEvent(
      event,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.append),
      activityEventStore: activityStore
    )

    let line = try XCTUnwrap(lines.values.first)
    XCTAssertFalse(line.contains(privateSentinel))
    XCTAssertTrue(line.contains("report_transition"))
    XCTAssertTrue(line.contains("available"))
    XCTAssertTrue(line.contains("zsh"))
    XCTAssertTrue(line.contains("accepted"))
    XCTAssertTrue(line.contains("\"ssh_remote_cwd_count\":\"1\""))
    XCTAssertTrue(line.contains("\"ssh_remote_cwd_duration_ms\":\"42\""))
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    )
    let attributes = try XCTUnwrap(object["attributes"] as? [String: Any])
    XCTAssertEqual(
      Set(attributes.keys),
      [
        "ssh_remote_cwd_operation",
        "ssh_remote_cwd_result",
        "ssh_remote_cwd_shell",
        "diagnostic.code",
        "ssh_remote_cwd_count",
        "ssh_remote_cwd_duration_ms",
      ]
    )
    XCTAssertTrue(try activityStore.recent(limit: 10).isEmpty)
  }

  func testActionActivityAndDiagnosticsCopyExcludeSSHIdentityAndPath() async throws {
    let path = "/SSH_ACTIVITY_DISPLAYED_PATH_SENTINEL"
    let host = "SSH_ACTIVITY_HOST_SENTINEL.invalid"
    let username = "SSH_ACTIVITY_USER_SENTINEL"
    let title = "SSH_ACTIVITY_TITLE_SENTINEL"
    let sessionID = "SSH_ACTIVITY_SESSION_SENTINEL"
    let localPath = "/SSH_ACTIVITY_LOCAL_CWD_SENTINEL"
    let profileID = try XCTUnwrap(UUID(uuidString: "a11ce000-0000-4000-8000-000000000003"))
    let profile = try SSHProfileEditableDraft(
      displayName: "SSH_ACTIVITY_PROFILE_SENTINEL",
      address: host,
      username: username
    ).makeProfile(id: profileID, createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let copiedText = RemoteCWDCopiedText()
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    defer {
      try? database.close()
      try? FileManager.default.removeItem(at: databaseURL)
    }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: copiedText.record,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace"),
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in nil }
    )
    let store = runtime.selectedWorkspaceTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let original = try XCTUnwrap(tab.paneContents.first)
    let pane = PaneContentRecord(
      id: original.id,
      displayIndex: original.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: identity,
        remoteCapabilitySessionID: sessionID,
        processState: .running,
        titleMetadata: TerminalTitleMetadata(programTitle: title)
      ),
      fallbackTitle: profile.displayName
    )
    _ = store.replacePaneContent(original.id, with: pane, in: tab.id)
    let authority = remoteCWDAuthority(identity: identity, paneID: pane.id)
    runtime.terminalRuntimeRegistry.sshRemoteCWDBindings[pane.id] = authority.binding
    runtime.terminalRuntimeRegistry.sshRemoteCapabilityGenerations[pane.id] = authority.generation
    runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshots[pane.id] = authority.ready
    runtime.terminalRuntimeRegistry.applySSHRemoteCWDSnapshot(
      authority.transition(path: path, revision: 1),
      paneContentID: pane.id,
      binding: authority.binding,
      generation: authority.generation
    )
    let context = runtime.currentActionContext(focusedWindowID: "window")
    XCTAssertEqual(context.selectedPane?.remoteCWD, path)
    func copyContext(_ actionContext: ActionContextSnapshot) async throws -> String {
      let expectedCount = copiedText.values.count + 1
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: "diagnostics.copy_action_context"), context: actionContext),
        .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      )
      for _ in 0..<40 where copiedText.values.count < expectedCount { await Task.yield() }
      return try XCTUnwrap(copiedText.values.last)
    }

    let copy = try await copyContext(context)
    XCTAssertTrue(copy.contains("selected_pane: sshTerminal"), copy)
    let browserPane = PaneActionContext(
      id: "browser-pane",
      index: 1,
      kind: .browser,
      title: "Safe Browser Title"
    )
    let mixedContext = ActionContextSnapshot(
      workspace: context.workspace,
      workspaceTab: WorkspaceTabContext(
        id: tab.id, index: 0, title: "Safe Browser Tab"),
      keyboardOwnerPane: browserPane,
      selectedPane: browserPane,
      deliveryTargetPane: browserPane,
      lastTerminalLikePane: TerminalLikeActionContext(
        id: pane.id,
        sourcePaneTitle: title,
        remoteCWD: path,
        resolvedTerminalContext: context.lastTerminalLikePane?.resolvedTerminalContext
      )
    )
    let mixedCopy = try await copyContext(mixedContext)
    XCTAssertTrue(mixedCopy.contains("workspace_tab: Safe Browser Tab"), mixedCopy)
    XCTAssertTrue(mixedCopy.contains("selected_pane: Safe Browser Title"), mixedCopy)
    XCTAssertFalse(mixedCopy.contains(title), mixedCopy)
    XCTAssertFalse(mixedCopy.contains(path), mixedCopy)

    let sshPane = try XCTUnwrap(context.selectedPane)
    let selectedSSHCopy = try await copyContext(
      ActionContextSnapshot(
        workspace: context.workspace,
        workspaceTab: context.workspaceTab,
        selectedPane: sshPane,
        deliveryTargetPane: browserPane,
        lastTerminalLikePane: mixedContext.lastTerminalLikePane
      ))
    XCTAssertTrue(selectedSSHCopy.contains("workspace_tab: sshTerminal"), selectedSSHCopy)
    XCTAssertTrue(selectedSSHCopy.contains("delivery_target_pane: Safe Browser Title"))

    let selectedBrowserCopy = try await copyContext(
      ActionContextSnapshot(
        workspace: context.workspace,
        workspaceTab: mixedContext.workspaceTab,
        selectedPane: browserPane,
        deliveryTargetPane: sshPane,
        lastTerminalLikePane: mixedContext.lastTerminalLikePane
      ))
    XCTAssertTrue(selectedBrowserCopy.contains("workspace_tab: Safe Browser Tab"))
    XCTAssertTrue(selectedBrowserCopy.contains("delivery_target_pane: sshTerminal"))

    let fallbackSSHCopy = try await copyContext(
      ActionContextSnapshot(
        workspace: context.workspace,
        workspaceTab: context.workspaceTab,
        lastTerminalLikePane: mixedContext.lastTerminalLikePane
      ))
    XCTAssertTrue(fallbackSSHCopy.contains("workspace_tab: sshTerminal"))

    let deliveryFallbackCopy = try await copyContext(
      ActionContextSnapshot(
        workspace: context.workspace,
        workspaceTab: mixedContext.workspaceTab,
        deliveryTargetPane: browserPane,
        lastTerminalLikePane: mixedContext.lastTerminalLikePane
      ))
    XCTAssertTrue(deliveryFallbackCopy.contains("workspace_tab: Safe Browser Tab"))

    let activityStore = ActivityEventStore(database: database)
    let selectedPane = try XCTUnwrap(context.selectedPane)
    let adversarialPane = PaneActionContext(
      id: selectedPane.id,
      index: selectedPane.index,
      kind: .sshTerminal,
      title: title,
      localCWD: localPath,
      remoteCWD: path,
      resolvedTerminalContext: selectedPane.resolvedTerminalContext
    )
    let adversarialContext = ActionContextSnapshot(
      workspace: context.workspace,
      workspaceTab: context.workspaceTab,
      keyboardOwnerPane: adversarialPane,
      selectedPane: adversarialPane,
      deliveryTargetPane: adversarialPane,
      lastTerminalLikePane: context.lastTerminalLikePane,
      repo: RepoActionContext(root: localPath, branch: "private")
    )
    XCTAssertNil(
      ActivityLaunchRecorder.record(
        .unavailable(ActionUnavailable(reason: "blocked", diagnosticCode: "blocked")),
        request: ActionRequest(id: "terminal.clear"),
        context: adversarialContext,
        store: activityStore
      )
    )

    let record = try XCTUnwrap(activityStore.recent(limit: 1).first)
    XCTAssertEqual(record.draft.context.paneID, pane.id)
    XCTAssertEqual(record.draft.context.paneKind, .sshTerminal)
    XCTAssertNil(record.draft.context.paneTitle)
    XCTAssertNil(record.draft.context.remoteContext)
    XCTAssertNil(record.draft.context.cwd)
    XCTAssertNil(record.draft.context.repoPath)
    let rawRows = try await DatabaseQueue(path: databaseURL.path).read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT COALESCE(pane_title, '') || COALESCE(cwd, '') ||
            COALESCE(repo_path, '') || COALESCE(host_alias, '') ||
            COALESCE(remote_context, '') || COALESCE(metadata, '')
          FROM activity_events
          """
      )
    }.joined()
    for sentinel in [
      path,
      localPath,
      host,
      username,
      title,
      sessionID,
      profile.displayName,
      profileID.uuidString,
    ] {
      XCTAssertFalse(copy.contains(sentinel), sentinel)
      XCTAssertFalse(rawRows.contains(sentinel), sentinel)
    }
  }
}

private final class RemoteCWDTraceLines: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.withLock { storage }
  }

  func append(_ line: String) {
    lock.withLock { storage.append(line) }
  }
}

private final class RemoteCWDCopiedText: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.withLock { storage }
  }

  func record(_ text: String) {
    lock.withLock { storage.append(text) }
  }
}

private struct RemoteCWDAuthorityFixture {
  let paneID: PaneContentID
  let binding: SSHRemoteCWDProcessBinding
  let generation: SSHCapabilityConnectionGeneration
  let sessionID: String
  let ready: SSHRemoteCapabilitySnapshot

  func transition(path: String?, revision: UInt64) -> SSHRemoteCWDStoreTransition {
    let snapshot = path.flatMap { path in
      SSHRemoteCWDReducer.reduce(
        nil,
        event: SSHRemoteCWDReducerEvent(
          authentication: .authenticated,
          report: SSHRemoteCWDReportInput(
            reporterInstanceID: try! SSHRemoteCWDReporterInstanceID("reporter"),
            reportSequence: 0,
            shell: .zsh,
            path: path
          ),
          paneContentID: paneID,
          processGeneration: binding.processGeneration,
          capabilityConnectionGeneration: generation,
          remoteCapabilitySessionID: sessionID,
          launchIdentity: binding.launchIdentity
        )
      ).state?.snapshot
    }
    return SSHRemoteCWDStoreTransition(
      revision: revision,
      paneContentID: paneID,
      processGeneration: binding.processGeneration,
      capabilityGeneration: generation,
      remoteCapabilitySessionID: sessionID,
      channel: binding.channel,
      launchIdentity: binding.launchIdentity,
      snapshot: snapshot,
      diagnostic: snapshot == nil ? .cleared : .accepted
    )
  }
}

private func remoteCWDAuthority(
  identity: SSHPaneLaunchIdentity,
  paneID: PaneContentID
) -> RemoteCWDAuthorityFixture {
  let generation = SSHCapabilityConnectionGeneration()
  let binding = SSHRemoteCWDProcessBinding(
    processGeneration: SSHProcessGeneration(),
    channel: SSHRemoteCWDChannel(),
    launchIdentity: identity,
    capabilityEnvironment: [:]
  )
  let sessionID = "runtime-session"
  var ready = SSHRemoteCapabilitySnapshot(paneContentID: paneID, generation: generation)
  for event in [
    SSHRemoteCapabilityEvent.evaluationStarted(paneContentID: paneID, generation: generation),
    .probeStarted(paneContentID: paneID, generation: generation),
    .bootstrapStarted(paneContentID: paneID, generation: generation),
    .helperStartBegan(paneContentID: paneID, generation: generation),
  ] {
    ready = SSHRemoteCapabilityReducer.reduce(ready, event: event)!
  }
  ready = SSHRemoteCapabilityReducer.reduce(
    ready,
    event: .becameReady(
      paneContentID: paneID,
      generation: generation,
      sessionID: sessionID,
      summary: try! SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible,
        capabilities: [.control, .filesystemTransport, .remoteToolIngress]
      )
    )
  )!
  return RemoteCWDAuthorityFixture(
    paneID: paneID,
    binding: binding,
    generation: generation,
    sessionID: sessionID,
    ready: ready
  )
}

private final class RemoteCWDCapabilityRuntimeDouble:
  SSHRemoteCapabilityBindingRuntimeManaging, @unchecked Sendable
{
  struct Start: @unchecked Sendable {
    let paneContentID: PaneContentID
    let processGeneration: SSHProcessGeneration
    let generation: SSHCapabilityConnectionGeneration
    let channel: SSHRemoteCWDChannel
    let launchIdentity: SSHPaneLaunchIdentity
    let sessionID: String
    let snapshotHandler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
    let remoteCWDHandler: @Sendable (SSHRemoteCWDStoreTransition) -> Void
  }

  private let lock = NSLock()
  private var recordedStarts: [Start] = []
  var starts: [Start] { lock.withLock { recordedStarts } }

  func start(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    launchIdentity: SSHPaneLaunchIdentity,
    environment _: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void,
    diagnosticHandler _: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    lock.withLock {
      recordedStarts.append(
        Start(
          paneContentID: paneContentID,
          processGeneration: processGeneration,
          generation: generation,
          channel: remoteCWDChannel,
          launchIdentity: launchIdentity,
          sessionID: UUID().uuidString,
          snapshotHandler: snapshotHandler,
          remoteCWDHandler: remoteCWDHandler
        )
      )
    }
  }

  func start(
    paneContentID _: PaneContentID,
    generation _: SSHCapabilityConnectionGeneration,
    launchIdentity _: SSHPaneLaunchIdentity,
    environment _: [String: String],
    snapshotHandler _: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler _: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {}

  func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot {
    let initial = SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
    return SSHRemoteCapabilityReducer.reduce(
      initial,
      event: .owningEnded(paneContentID: paneContentID, generation: generation)
    )!
  }

  func publishReady(_ start: Start) {
    start.snapshotHandler(readySnapshot(start))
  }

  func publishDegraded(_ start: Start) {
    let ready = readySnapshot(start)
    start.snapshotHandler(
      SSHRemoteCapabilityReducer.reduce(
        ready,
        event: .requiredTransportFailed(
          paneContentID: start.paneContentID,
          generation: start.generation,
          diagnostic: .malformedFrame
        )
      )!
    )
  }

  func publishCWD(_ start: Start, path: String, revision: UInt64) {
    let reduction = SSHRemoteCWDReducer.reduce(
      nil,
      event: SSHRemoteCWDReducerEvent(
        authentication: .authenticated,
        report: SSHRemoteCWDReportInput(
          reporterInstanceID: try! SSHRemoteCWDReporterInstanceID("reporter"),
          reportSequence: 0,
          shell: .zsh,
          path: path
        ),
        paneContentID: start.paneContentID,
        processGeneration: start.processGeneration,
        capabilityConnectionGeneration: start.generation,
        remoteCapabilitySessionID: start.sessionID,
        launchIdentity: start.launchIdentity
      )
    )
    start.remoteCWDHandler(
      SSHRemoteCWDStoreTransition(
        revision: revision,
        paneContentID: start.paneContentID,
        processGeneration: start.processGeneration,
        capabilityGeneration: start.generation,
        remoteCapabilitySessionID: start.sessionID,
        channel: start.channel,
        launchIdentity: start.launchIdentity,
        snapshot: reduction.state?.snapshot,
        diagnostic: reduction.state?.snapshot == nil ? .currentInvalid : .accepted
      )
    )
  }

  private func readySnapshot(_ start: Start) -> SSHRemoteCapabilitySnapshot {
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneContentID,
      generation: start.generation
    )
    for event in [
      SSHRemoteCapabilityEvent.evaluationStarted(
        paneContentID: start.paneContentID, generation: start.generation),
      .probeStarted(paneContentID: start.paneContentID, generation: start.generation),
      .bootstrapStarted(paneContentID: start.paneContentID, generation: start.generation),
      .helperStartBegan(paneContentID: start.paneContentID, generation: start.generation),
    ] {
      snapshot = SSHRemoteCapabilityReducer.reduce(snapshot, event: event)!
    }
    return SSHRemoteCapabilityReducer.reduce(
      snapshot,
      event: .becameReady(
        paneContentID: start.paneContentID,
        generation: start.generation,
        sessionID: start.sessionID,
        summary: try! SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible,
          capabilities: [.control, .filesystemTransport, .remoteToolIngress]
        )
      )
    )!
  }
}

@MainActor
private final class RemoteCWDTerminalAdapterDouble: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter, SSHProcessEvidenceReportingAdapter
{
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshProcessEvidenceHandler?(request.paneContentID, request.generation, .execSucceeded)
    return .running(request.paneContentID)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
