import AppKit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class TerminalConfigReloadCoordinatorTests: XCTestCase {
  func testBridgeReportsMissingImportedGhosttyConfigWithoutRenderingConfigFile() throws {
    var config = IbudoConfig.defaults
    config.ghostty.configPath = "/missing/ghostty/config"
    config.ghostty.readUserConfig = true
    let configuration = configurationResult(config: config)

    let effective = TerminalConfigRuntimeBridge().resolve(
      paneContent: terminalPane(),
      environment: [:],
      configuration: configuration
    )

    XCTAssertFalse(effective.contents.contains("config-file ="))
    XCTAssertEqual(effective.diagnostics.map(\.diagnosticCode), ["terminal_config_import_missing"])
  }

  func testBridgeReportsUnknownPaneProfileWhenPerPaneProfilesAreEnabled() throws {
    var config = IbudoConfig.defaults
    config.terminal.perPane.enabled = true
    let pane = terminalPane(
      terminalContext: TerminalPaneContext(
        requestedCWD: "/tmp",
        terminalProfileID: "does-not-exist"
      )
    )

    let effective = TerminalConfigRuntimeBridge().resolve(
      paneContent: pane,
      environment: [:],
      configuration: configurationResult(config: config)
    )

    XCTAssertEqual(effective.diagnostics.map(\.diagnosticCode), ["terminal_config_unknown_profile"])
  }

  func testReloadAppliesConfigToLiveTerminalPanes() throws {
    let harness = try TerminalConfigReloadHarness.make()

    let result = harness.coordinator.reload(configuration: harness.configuration)

    XCTAssertEqual(result.appliedCount, 1)
    XCTAssertEqual(result.failedCount, 0)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
  }

  func testReloadActionSucceedsWhenCoordinatorAppliesConfig() throws {
    let harness = try TerminalConfigReloadHarness.make()
    let actions = TerminalConfigActionHandlers.reloadBacked(
      harness.coordinator,
      configuration: harness.configuration
    )

    let result = actions.reloadConfig(ActionContextSnapshot())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
  }

  func testReloadActionReturnsFailedTerminalApplicationDiagnostic() throws {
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
      guard case .failed(let failure) = actions.reloadConfig(ActionContextSnapshot()) else {
        XCTFail("Expected terminal apply failure")
        continue
      }
      XCTAssertEqual(failure.diagnostic.diagnosticCode, code)
      XCTAssertFalse(failure.message.isEmpty)
    }
  }

  func testReloadActionReadsEditedConfigurationFile() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [terminal.profile.global]
    font_size = 14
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
    font_size = 21
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let result = actions.reloadConfig(ActionContextSnapshot())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config")))
    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("font-size = 21") == true)
    XCTAssertFalse(harness.adapter.lastAcceptedContents?.contains("font-size = 14") == true)
  }

  func testReloadActionKeepsPreviousValidConfigurationAfterInvalidEdit() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [terminal.profile.global]
    font_size = 14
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
    font_size =
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    guard case .failed(let failure) = actions.reloadConfig(ActionContextSnapshot()) else {
      return XCTFail("Expected invalid configuration to fail reload")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "terminal_config_reload_failed")

    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("font-size = 14") == true)

    try """
    [terminal.profile.global]
    font_size = 21
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    _ = actions.reloadConfig(ActionContextSnapshot())

    XCTAssertTrue(harness.adapter.lastAcceptedContents?.contains("font-size = 21") == true)
    XCTAssertFalse(harness.adapter.lastAcceptedContents?.contains("font-size = 14") == true)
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
      paneContent: terminalPane(),
      environment: [:],
      configuration: configurationResult(config: config)
    )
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
private struct TerminalConfigReloadHarness {
  let configuration: ConfigurationBootstrapResult?
  let adapter: RecordingReloadingTerminalRuntimeAdapter
  let registry: TerminalRuntimeRegistry
  let coordinator: TerminalConfigReloadCoordinator
  let activityEventStore: ActivityEventStore?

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
      ? ActivityEventStore(database: try StorageTestFixture.migratedDatabase()) : nil
    let tab = try XCTUnwrap(store.tabs.first)
    let pane = try XCTUnwrap(tab.paneContents.first)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tab.id,
        paneContentID: pane.id,
        paneIndex: pane.displayIndex,
        requestedCWD: pane.terminalContext?.requestedCWD ?? "/tmp",
        environment: TerminalRuntimeBootstrap.terminalEnvironment(for: pane, in: tab.id),
        profileID: pane.terminalContext?.terminalProfileID,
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
private final class RecordingReloadingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalRuntimeConfigurationReloadingAdapter
{
  private let reloadResult: TerminalConfigReloadResult?
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private(set) var prepareCallCount = 0
  private(set) var reloadCallCount = 0
  private(set) var reloadedPaneContentIDs: [PaneContentID] = []
  private(set) var lastAcceptedContents: String?

  init(reloadResult: TerminalConfigReloadResult? = nil) {
    self.reloadResult = reloadResult
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    handles.insert(request.paneContentID)
    lastAcceptedContents = request.effectiveConfiguration?.contents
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
