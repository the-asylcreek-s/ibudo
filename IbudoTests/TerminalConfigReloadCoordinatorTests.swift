import AppKit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class TerminalConfigReloadCoordinatorTests: XCTestCase {
  func testPublishedPolicyMatchesLocalLaunchForConfiguredInputs() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("tp-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let localCWD = root.appendingPathComponent("local", isDirectory: true)
    let forwardedCWD = root.appendingPathComponent("forwarded", isDirectory: true)
    try FileManager.default.createDirectory(at: localCWD, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: forwardedCWD, withIntermediateDirectories: true)
    let script = root.appendingPathComponent("launch.sh")
    try #"""
      printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$POLICY_MARKER" "$LANG" "$GHOSTTY_RESOURCES_DIR" "$ZDOTDIR" > result.tmp
      mv result.tmp result
      """#.write(to: script, atomically: true, encoding: .utf8)
    let ghostty = root.appendingPathComponent("ghostty.conf")
    try """
      command = direct:/bin/sh \(script.path) alpha beta
      env = POLICY_MARKER=configured
      env = LANG=en_US.UTF-8
      """.write(to: ghostty, atomically: true, encoding: .utf8)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
      [ghostty]
      config_path = "\(ghostty.path)"
      [terminal]
      when_last_pane_exits = "close_workspace_tab"
      new_pane_position = "after_current"
      [terminal.profile.global]
      shell_integration = false
      """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let config = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root)).bootstrap()
    let bridge = TerminalConfigRuntimeBridge()
    let policy = try bridge.ownerPolicy(configuration: config)
    let policyData = try JSONEncoder().encode(policy)
    try policyData.write(to: root.appendingPathComponent("terminal-policy.json"), options: .atomic)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: policyData) as? [String: Any])
    XCTAssertEqual(payload["whenLastPaneExits"] as? String, "close_workspace_tab")
    XCTAssertEqual(payload["newPanePosition"] as? String, "after_current")
    XCTAssertEqual(payload["newTabPosition"] as? String, "end")
    XCTAssertEqual(payload["shellIntegration"] as? Bool, false)

    let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent(".build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/terminal-server")
    let socket = root.appendingPathComponent("s").path
    let server = Process()
    server.executableURL = helper
    server.arguments = ["--socket", socket, "--state-dir", root.path]
    server.environment = ["HOME": root.path, "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "LANG": "C"]
    try server.run()
    defer {
      if server.isRunning { kill(server.processIdentifier, SIGKILL) }
      server.waitUntilExit()
    }
    let local = LocalServerService(socketPath: socket, start: { ("fixture", false) })
    let effective = bridge.resolve(configuration: config)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(local), makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: root, shellIntegrationProcessEnvironment: [
        "HOME": root.path, "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin",
      ], shellIntegrationFileExists: { _ in true })
    _ = adapter.prepare(LocalTerminalLaunchRequest(
      workspaceTabID: "tab", paneContentID: "local", paneIndex: 1,
      requestedCWD: localCWD.path, effectiveConfiguration: effective))
    defer { adapter.destroy("local") }
    let session = try XCTUnwrap(adapter.handles["local"]?.localServerSession)
    try await eventually { FileManager.default.fileExists(atPath: socket) }
    session.attachSurface()
    session.resizeRequested(.init(
      columns: 80, rows: 24, widthPixels: 640, heightPixels: 384,
      cellWidthPixels: 8, cellHeightPixels: 16))
    session.acknowledge(columns: 80, rows: 24)
    let stream = try LocalServerConnection(path: socket)
    defer { stream.stop() }
    stream.send([
      "op": "attach", "backend": "ghostty", "terminalID": "forwarded", "hostDefaults": true,
      "cwd": forwardedCWD.path, "cols": 80, "rows": 24,
    ])
    let localResult = localCWD.appendingPathComponent("result")
    let forwardedResult = forwardedCWD.appendingPathComponent("result")
    try await eventually {
      FileManager.default.fileExists(atPath: localResult.path)
        && FileManager.default.fileExists(atPath: forwardedResult.path)
    }
    let localInputs = try String(contentsOf: localResult, encoding: .utf8)
    XCTAssertEqual(localInputs, "alpha|beta|configured|en_US.UTF-8||\n")
    XCTAssertEqual(try String(contentsOf: forwardedResult, encoding: .utf8), localInputs)
  }

  func testBridgeReportsMissingImportedGhosttyConfigWithoutRenderingConfigFile() throws {
    var config = IbudoConfig.defaults
    config.ghostty.configPath = "/missing/ghostty/config"
    config.ghostty.readUserConfig = true
    let configuration = configurationResult(config: config)

    let effective = TerminalConfigRuntimeBridge().resolve(configuration: configuration)

    XCTAssertFalse(effective.contents.contains("config-file ="))
    XCTAssertEqual(effective.diagnostics.map(\.diagnosticCode), ["terminal_config_import_missing"])
  }

  func testReadPersistedPolicyCanonicalizesKeyOrderAndRejectsIncompatibleVersions() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("tp-read-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let bridge = TerminalConfigRuntimeBridge()
    let policy = try bridge.ownerPolicy(
      configuration: configurationResult(config: .defaults),
      controlSocketPath: "/tmp/test-control.sock")
    let expectedCanonical = try TerminalConfigRuntimeBridge.encode(policy)

    // Write with unsorted keys (simulating Go's JSON serialization order).
    let unsortedData = try JSONEncoder().encode(policy)
    let fileURL = root.appendingPathComponent("terminal-policy.json")
    try unsortedData.write(to: fileURL)
    XCTAssertEqual(TerminalConfigRuntimeBridge.readPersistedPolicy(at: fileURL), expectedCanonical)

    // Reject an incompatible version number.
    var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: unsortedData) as? [String: Any])
    raw["version"] = 2
    try JSONSerialization.data(withJSONObject: raw).write(to: fileURL)
    XCTAssertNil(TerminalConfigRuntimeBridge.readPersistedPolicy(at: fileURL))

    // Missing file returns nil.
    XCTAssertNil(
      TerminalConfigRuntimeBridge.readPersistedPolicy(
        at: root.appendingPathComponent("missing.json")))
  }

  func testReloadAppliesConfigToLiveTerminalPanes() throws {
    let harness = try TerminalConfigReloadHarness.make()

    let result = harness.coordinator.reload(configuration: harness.configuration)

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(result.failedCount, 0)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
  }

  private func reload(_ actions: TerminalConfigActionHandlers) async -> ActionDispatchResult {
    let request = ActionRequest(id: "terminal.reload_config")
    return (try? await actions.reloadConfig(request, ActionContextSnapshot(), .none) { $0() })
      ?? .unavailable(ActionUnavailable(reason: "threw", diagnosticCode: "test_threw"))
  }

  func testReloadActionReturnsFailedTerminalApplicationDiagnostic() async throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let configuration = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()
    let code = "terminal_config_reload_unsupported"
    let harness = try TerminalConfigReloadHarness.make(
      configuration: configuration,
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "pane-1", diagnosticCode: code, message: "Unsupported reload"))
    )

    let owner = AppConfigurationOwner(configuration: configuration)
    owner.applyTerminals = { harness.coordinator.reload(configuration: $0) }
    for configurationOwner in [nil, owner] {
      let actions = TerminalConfigActionHandlers.reloadBacked(
        harness.coordinator,
        configurationProvider: TerminalConfigReloadConfigurationProvider(
          configuration: configuration, owner: configurationOwner)
      )
      guard case .failed(let failure) = await reload(actions) else {
        XCTFail("Expected terminal apply failure")
        continue
      }
      XCTAssertEqual(failure.diagnostic.diagnosticCode, code)
      XCTAssertFalse(failure.message.isEmpty)
    }
  }

  func testReloadActionReadsEditedConfigurationFile() async throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [terminal.profile.global]
    shell_integration = true
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let configuration = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let actions = TerminalConfigActionHandlers.reloadBacked(
      harness.coordinator,
      configuration: harness.configuration
    )

    try """
    [terminal.profile.global]
    shell_integration = false
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let result = await reload(actions)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("shell-integration = none") == true)
    XCTAssertFalse(harness.adapter.lastAcceptedContents?.contains("shell-integration = detect") == true)
  }

  func testReloadActionKeepsPreviousValidConfigurationAfterInvalidEdit() async throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [terminal.profile.global]
    shell_integration = true
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let configuration = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let actions = TerminalConfigActionHandlers.reloadBacked(
      harness.coordinator,
      configuration: harness.configuration
    )

    try """
    [terminal.profile.global]
    shell_integration =
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    guard case .failed(let failure) = await reload(actions) else {
      return XCTFail("Expected invalid configuration to fail reload")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "terminal_config_reload_failed")

    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("shell-integration = detect") == true)

    try """
    [terminal.profile.global]
    shell_integration = false
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    _ = await reload(actions)

    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("shell-integration = none") == true)
    XCTAssertFalse(harness.adapter.lastAcceptedContents?.contains("shell-integration = detect") == true)
  }

  func testReloadDoesNotReplaceLiveConfigWhenImportedGhosttyConfigBecomesUnreadable() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let importedConfig = root.appendingPathComponent("ghostty.conf")
    try "font-size = 19\n".write(to: importedConfig, atomically: true, encoding: .utf8)
    var config = IbudoConfig.defaults
    config.ghostty.configPath = importedConfig.path
    config.ghostty.readUserConfig = true
    let initial = TerminalConfigRuntimeBridge().resolve(
      configuration: configurationResult(config: config))
    let harness = try TerminalConfigReloadHarness.make(initialConfiguration: initial)

    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: importedConfig.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: importedConfig.path)
    }

    let result = harness.coordinator.reload(configuration: configurationResult(config: config))

    XCTAssertEqual(result.appliedCount, 0)
    XCTAssertEqual(result.failedCount, 1)
    XCTAssertEqual(result.failureDiagnosticCode, "terminal_config_import_unreadable")
    XCTAssertEqual(harness.adapter.reloadCallCount, 0)
    XCTAssertEqual(harness.adapter.lastAcceptedContents, initial.contents)
  }

  func testReloadWithImportedConfigTypoAppliesAndRecordsOneWarning() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let importedConfig = root.appendingPathComponent("ghostty.conf")
    try "cursor-style = Bearer sekret123\nfont-size = 19\n"
      .write(to: importedConfig, atomically: true, encoding: .utf8)
    var config = IbudoConfig.defaults
    config.ghostty.configPath = importedConfig.path
    config.ghostty.readUserConfig = true
    let configuration = configurationResult(config: config)
    let harness = try TerminalConfigReloadHarness.make(
      configuration: configuration, includeActivityStore: true)

    let summary = harness.coordinator.reload(configuration: configuration)

    XCTAssertEqual(summary.appliedCount, 1)
    XCTAssertEqual(summary.failedCount, 0)
    let events = try XCTUnwrap(harness.activityEventStore?.recent(limit: 10)).map(\.draft)
    let warnings = events.filter { $0.eventType == "terminal.config.import_warning" }
    XCTAssertEqual(warnings.count, 1)
    let warning = try XCTUnwrap(warnings.first)
    XCTAssertEqual(warning.diagnosticCode, "terminal_config_import_warning")
    XCTAssertEqual(warning.severity, .warning)
    XCTAssertEqual(warning.category, .config)
    XCTAssertTrue(try XCTUnwrap(warning.message).contains("cursor-style"))
    XCTAssertFalse(try XCTUnwrap(warning.message).contains("sekret123"))
    XCTAssertEqual(events.first?.diagnosticCode, "terminal_config_import_warning")

    try "font-size = 20\n".write(to: importedConfig, atomically: true, encoding: .utf8)
    _ = harness.coordinator.reload(configuration: configuration)

    let after = try XCTUnwrap(harness.activityEventStore?.recent(limit: 10)).map(\.draft)
    XCTAssertEqual(after.filter { $0.eventType == "terminal.config.import_warning" }.count, 1)
    XCTAssertEqual(after.first?.diagnosticCode, "terminal_config_reload_succeeded")
  }

  func testFailedReloadRecordsTerminalActivityDiagnostic() throws {
    let harness = try TerminalConfigReloadHarness.make(
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "pane-1",
          diagnosticCode: "terminal_config_reload_unsupported",
          message: "unsupported reload"
        )),
      includeActivityStore: true
    )

    _ = harness.coordinator.reload(configuration: harness.configuration)

    let event = try XCTUnwrap(harness.activityEventStore?.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.category, .terminal)
    XCTAssertEqual(event.eventType, "terminal.config.reload")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.diagnosticCode, "terminal_config_reload_unsupported")
  }

  func testSuccessfulChangedReloadRecordsTerminalActivityDiagnostic() throws {
    let harness = try TerminalConfigReloadHarness.make(includeActivityStore: true)

    _ = harness.coordinator.reload(configuration: harness.configuration)

    let event = try XCTUnwrap(harness.activityEventStore?.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.category, .terminal)
    XCTAssertEqual(event.eventType, "terminal.config.reload")
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.diagnosticCode, "terminal_config_reload_succeeded")
  }

  func testUnchangedReloadDoesNotRecordSuccessActivityDiagnostic() throws {
    let harness = try TerminalConfigReloadHarness.make(
      reloadResult: .unchanged(PaneContentID("pane-1"), fingerprint: "same"),
      includeActivityStore: true
    )

    _ = harness.coordinator.reload(configuration: harness.configuration)

    XCTAssertEqual(try harness.activityEventStore?.recent(limit: 10), [])
  }

  func testReloadPreservesTerminalMetadataAndHandle() throws {
    let harness = try TerminalConfigReloadHarness.make()
    harness.registry.updateMetadataSnapshot(for: "pane-1") { snapshot in
      snapshot.reportedCWD = "/tmp/reported"
      snapshot.titleMetadata = TerminalTitleMetadata(programTitle: "vim")
      snapshot.titleSource = .program
      snapshot.shellIntegrationStatus = .injected
    }
    harness.registry.updateRuntimeMetadataSnapshot(for: "pane-1") { snapshot in
      snapshot.progressMetadata = TerminalProgressMetadata(state: .set, percent: 42)
    }
    let prepareCallCount = harness.adapter.prepareCallCount

    let result = harness.coordinator.reload(configuration: harness.configuration)

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(harness.adapter.prepareCallCount, prepareCallCount)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.state, .running)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.reportedCWD, "/tmp/reported")
    XCTAssertEqual(
      harness.registry.debugSnapshot(for: "pane-1")?.titleMetadata.programTitle,
      "vim"
    )
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.titleSource, .program)
    XCTAssertEqual(
      harness.registry.debugSnapshot(for: "pane-1")?.shellIntegrationStatus,
      .injected
    )
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.state, .set)
    XCTAssertEqual(harness.registry.debugSnapshot(for: "pane-1")?.progressMetadata.percent, 42)
  }

  func testReloadUsesSelectedWorkspaceTabStoreProvider() throws {
    let baseStore = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "base-tab"),
      paneContentIDAllocator: {
        "base-pane-1"
      }
    )
    let selectedStore = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "selected-tab"),
      paneContentIDAllocator: {
        "selected-pane-1"
      }
    )
    let adapter = RecordingReloadingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let baseTab = try XCTUnwrap(baseStore.tabs.first)
    let basePane = try XCTUnwrap(baseTab.paneContents.first)
    let selectedTab = try XCTUnwrap(selectedStore.tabs.first)
    let selectedPane = try XCTUnwrap(selectedTab.paneContents.first)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: baseTab.id,
        paneContentID: basePane.id,
        paneIndex: basePane.displayIndex,
        requestedCWD: "/tmp/base"
      )
    )
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: selectedTab.id,
        paneContentID: selectedPane.id,
        paneIndex: selectedPane.displayIndex,
        requestedCWD: "/tmp/selected"
      )
    )
    let coordinator = TerminalConfigReloadCoordinator(
      storeProvider: { selectedStore },
      registry: registry
    )

    let result = coordinator.reload(configuration: configurationResult(config: .defaults))

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(adapter.reloadedPaneContentIDs, ["selected-pane-1"])
  }

  func testReloadAppliesConfigAcrossWorkspaceStores() throws {
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let baseStore = workspaceStore.selectedTabStore
    _ = workspaceStore.createWorkspace(name: "Feature")
    let featureStore = workspaceStore.selectedTabStore
    let adapter = RecordingReloadingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    for store in [baseStore, featureStore] {
      let tab = try XCTUnwrap(store.tabs.first)
      let pane = try XCTUnwrap(tab.paneContents.first)
      _ = registry.prepareLocalTerminal(
        LocalTerminalLaunchRequest(
          workspaceTabID: tab.id,
          paneContentID: pane.id,
          paneIndex: pane.displayIndex,
          requestedCWD: pane.terminalContext?.requestedCWD ?? "/tmp"
        )
      )
    }
    let coordinator = TerminalConfigReloadCoordinator(
      storeProvider: { workspaceStore.selectedTabStore },
      allStoreProvider: { workspaceStore.workspaces.map(\.tabStore) },
      registry: registry
    )

    let result = coordinator.reload(configuration: configurationResult(config: .defaults))

    XCTAssertEqual(result.appliedCount, 2)
    XCTAssertEqual(adapter.reloadedPaneContentIDs, ["pane-1", "pane-2"])
  }

  func testReloadReachesForwardedTargetsAlongsideLocal() throws {
    let local = try preparedTarget(prefix: "local")
    let forwarded = try preparedTarget(prefix: "forwarded")
    let coordinator = TerminalConfigReloadCoordinator(
      storeProvider: { local.store }, registry: local.registry,
      forwardedTargets: {
        [ForwardedTerminalReloadTarget(stores: [forwarded.store], registry: forwarded.registry)]
      })

    let result = coordinator.reload(configuration: configurationResult(config: .defaults))

    XCTAssertEqual(result.appliedCount, 2)
    XCTAssertEqual(local.adapter.reloadCallCount, 1)
    XCTAssertEqual(forwarded.adapter.reloadCallCount, 1)
  }

  func testForwardedReloadFailureDoesNotBlockLocalReload() throws {
    let local = try preparedTarget(prefix: "local")
    let forwarded = try preparedTarget(
      prefix: "forwarded",
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "forwarded-pane", diagnosticCode: "terminal_config_runtime_rejected",
          message: "rejected")))
    let coordinator = TerminalConfigReloadCoordinator(
      storeProvider: { local.store }, registry: local.registry,
      forwardedTargets: {
        [ForwardedTerminalReloadTarget(stores: [forwarded.store], registry: forwarded.registry)]
      })

    let result = coordinator.reload(configuration: configurationResult(config: .defaults))

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(result.failedCount, 1)
    XCTAssertEqual(local.adapter.reloadCallCount, 1)
    XCTAssertEqual(forwarded.adapter.reloadCallCount, 1)
  }

  func testOwnerPolicyBytesOnlyChangeWithTheLaunchPolicy() throws {
    func bytes(_ edit: (inout IbudoConfig) -> Void) throws -> Data {
      var config = IbudoConfig.defaults
      edit(&config)
      return try TerminalConfigRuntimeBridge.encode(
        TerminalConfigRuntimeBridge().ownerPolicy(configuration: configurationResult(config: config)))
    }
    let original = try bytes { _ in }

    XCTAssertEqual(try bytes { _ in }, original)
    XCTAssertEqual(try bytes { $0.appearance.backgroundOpacity = 0.9 }, original)
    XCTAssertEqual(try bytes { $0.appearance.monoFontSize = 20 }, original)
    XCTAssertNotEqual(try bytes { $0.terminal.newPanePosition = .afterCurrent }, original)
  }

  func testReloadReachesManagedSSHPanesLocalAndForwarded() throws {
    for forwarded in [false, true] {
      let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "ssh-tab"))
      let adapter = RecordingReloadingTerminalRuntimeAdapter()
      let registry = TerminalRuntimeRegistry(adapter: adapter)
      guard
        case .created = store.createSSHTerminalPane(
          launchIdentity: .testProfile(address: "prod"), paneID: "ssh-1")
      else { return XCTFail("Could not add the SSH pane") }
      let tab = try XCTUnwrap(store.tabs.first)
      let pane = try XCTUnwrap(tab.paneContents.first { $0.id == "ssh-1" })
      try registry.prepareManagedSSHPaneForTesting(pane, in: tab.id)
      let coordinator: TerminalConfigReloadCoordinator
      if forwarded {
        let local = try preparedTarget(prefix: "local")
        coordinator = TerminalConfigReloadCoordinator(
          storeProvider: { local.store }, registry: local.registry,
          forwardedTargets: { [ForwardedTerminalReloadTarget(stores: [store], registry: registry)] })
      } else {
        coordinator = TerminalConfigReloadCoordinator(store: store, registry: registry)
      }

      _ = coordinator.reload(configuration: configurationResult(config: .defaults))

      XCTAssertTrue(adapter.reloadedPaneContentIDs.contains("ssh-1"), "forwarded: \(forwarded)")
    }
  }

  private func preparedTarget(
    prefix: String, reloadResult: TerminalConfigReloadResult? = nil
  ) throws -> (
    store: WorkspaceTabStore, registry: TerminalRuntimeRegistry,
    adapter: RecordingReloadingTerminalRuntimeAdapter
  ) {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "\(prefix)-tab"))
    let adapter = RecordingReloadingTerminalRuntimeAdapter(reloadResult: reloadResult)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let tab = try XCTUnwrap(store.tabs.first)
    let pane = try XCTUnwrap(tab.paneContents.first)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tab.id, paneContentID: pane.id, paneIndex: pane.displayIndex,
        requestedCWD: "/tmp"))
    return (store, registry, adapter)
  }
}

private func temporaryDirectory() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent(
      "ibudo-terminal-config-reload-coordinator-tests-\(UUID().uuidString)",
      isDirectory: true
    )
}

private func configurationResult(
  config: IbudoConfig,
  sourcePresence: ConfigurationSourcePresence = .init()
) -> ConfigurationBootstrapResult {
  ConfigurationBootstrapResult(
    config: config,
    configSourcePresence: sourcePresence,
    keymap: .defaults,
    paths: ConfigurationPaths(
      configURL: URL(fileURLWithPath: "/tmp/ibudo/config.toml"),
      keymapURL: URL(fileURLWithPath: "/tmp/ibudo/keymap.jsonc")
    ),
    createdFiles: [],
    configState: .loaded,
    keymapState: .loaded,
    diagnostics: []
  )
}

private func terminalPane(
  terminalContext: TerminalPaneContext = TerminalPaneContext(requestedCWD: "/tmp")
) -> PaneContentRecord {
  PaneContentRecord(
    id: "pane-1",
    displayIndex: 1,
    kind: .terminal,
    terminalContext: terminalContext,
    fallbackTitle: "Terminal 1"
  )
}

@MainActor
struct TerminalConfigReloadHarness {
  let configuration: ConfigurationBootstrapResult?
  let adapter: RecordingReloadingTerminalRuntimeAdapter
  let registry: TerminalRuntimeRegistry
  let coordinator: TerminalConfigReloadCoordinator
  let activityEventStore: InMemoryActivityEventSink?

  static func make(
    configuration: ConfigurationBootstrapResult? = nil,
    initialConfiguration: EffectiveTerminalConfiguration? = nil,
    reloadResult: TerminalConfigReloadResult? = nil,
    includeActivityStore: Bool = false
  ) throws -> Self {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let adapter = RecordingReloadingTerminalRuntimeAdapter(reloadResult: reloadResult)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let activityEventStore =
      includeActivityStore
      ? InMemoryActivityEventSink() : nil
    let tab = try XCTUnwrap(store.tabs.first)
    let pane = try XCTUnwrap(tab.paneContents.first)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tab.id,
        paneContentID: pane.id,
        paneIndex: pane.displayIndex,
        requestedCWD: pane.terminalContext?.requestedCWD ?? "/tmp",
        environment: TerminalRuntimeBootstrap.terminalEnvironment(for: pane, in: tab.id),
        effectiveConfiguration: initialConfiguration
      )
    )
    return Self(
      configuration: configuration,
      adapter: adapter,
      registry: registry,
      coordinator: TerminalConfigReloadCoordinator(
        store: store,
        registry: registry,
        activityEventStore: activityEventStore
      ),
      activityEventStore: activityEventStore
    )
  }
}

@MainActor
final class RecordingReloadingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalRuntimeConfigurationReloadingAdapter, ManagedSSHTerminalRuntimeAdapter
{
  private let reloadResult: TerminalConfigReloadResult?
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private(set) var prepareCallCount = 0
  private(set) var reloadCallCount = 0
  private(set) var reloadedPaneContentIDs: [PaneContentID] = []
  private(set) var lastAcceptedContents: String?
  private(set) var managedSSHRequests: [ManagedSSHTerminalPreparationRequest] = []

  init(reloadResult: TerminalConfigReloadResult? = nil) {
    self.reloadResult = reloadResult
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    handles.insert(request.paneContentID)
    lastAcceptedContents = request.effectiveConfiguration?.contents
    return .running(request.paneContentID)
  }

  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    managedSSHRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }

    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }

    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }

  func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult {
    reloadCallCount += 1
    reloadedPaneContentIDs.append(paneContentID)
    if let reloadResult {
      return reloadResult
    }
    lastAcceptedContents = configuration.contents
    return .applied(paneContentID, fingerprint: configuration.fingerprint)
  }
}
