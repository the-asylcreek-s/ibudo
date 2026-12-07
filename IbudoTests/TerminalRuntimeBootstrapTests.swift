import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import SwiftUI
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class TerminalRuntimeBootstrapTests: XCTestCase {
  func testBootstrapPreparesInitialTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    XCTAssertIdentical(
      runtime.terminalRuntimeRegistry.hostView(for: "pane-1"), adapter.hostView(for: "pane-1"))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.prepareRequests.first?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.prepareRequests.first?.paneIndex, 1)
    XCTAssertEqual(adapter.prepareRequests.first?.requestedCWD, "/tmp/ibudo-bootstrap")
    XCTAssertEqual(
      adapter.prepareRequests.first?.environment,
      [
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": "pane-1",
        "IBUDO_PANE_INDEX": "1",
      ]
    )
  }

  private static func splitRight(
    in runtime: IbudoRuntime, surface: BonsplitWorkspaceTabSurface
  ) -> PaneContentID? {
    runtime.workspaceTabStore.splitTestPane(
      from: "pane-1", surface: surface,
      prepare: { runtime.terminalRuntimeBootstrap.prepare($0, in: $1) })
  }

  func testAcceptedSplitPreparesNewTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.prepareRequests.last?.paneIndex, 2)
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-bootstrap")
  }

  func testSplitTerminalEnvironmentIncludesLocalControlIdentityAfterEndpointStartup() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let endpoint = StubLocalControlEndpoint(socketPath: "/tmp/ibudo-control.sock")
    let runtime = try Self.runtime(
      adapter: adapter,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in endpoint }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))
    XCTAssertEqual(
      adapter.prepareRequests.last?.environment,
      [
        "IBUDO_SOCKET_PATH": "/tmp/ibudo-control.sock",
        "IBUDO_APP_BOOT_ID": runtime.localControlRuntimeIdentity.appBootID,
        "IBUDO_WORKSPACE_ID": WorkspaceStore.defaultWorkspaceID.rawValue,
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": "pane-2",
        "IBUDO_PANE_INDEX": "2",
      ]
    )
  }

  func testInitialTerminalEnvironmentIncludesLocalControlIdentityAfterEndpointStartup() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let endpoint = StubLocalControlEndpoint(socketPath: "/tmp/ibudo-control.sock")
    let runtime = try Self.runtime(
      adapter: adapter,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in endpoint }
    )

    XCTAssertEqual(
      adapter.prepareRequests.first?.environment,
      [
        "IBUDO_SOCKET_PATH": "/tmp/ibudo-control.sock",
        "IBUDO_APP_BOOT_ID": runtime.localControlRuntimeIdentity.appBootID,
        "IBUDO_WORKSPACE_ID": WorkspaceStore.defaultWorkspaceID.rawValue,
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": "pane-1",
        "IBUDO_PANE_INDEX": "1",
      ]
    )
  }

  func testAcceptedSplitInheritsLiveReportedTerminalCWD() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let defaultCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: defaultCWD) }
    let reportedCWD = defaultCWD.appendingPathComponent("subdir")
    try FileManager.default.createDirectory(at: reportedCWD, withIntermediateDirectories: true)
    let runtime = try Self.runtime(adapter: adapter, defaultTerminalCWD: defaultCWD.path)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    adapter.emitWorkingDirectory("pane-1", cwd: reportedCWD.path)
    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, reportedCWD.path)
  }

  func testPrepareExistingTerminalsPreparesVisibleSSHTerminalOnce() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let store = WorkspaceTabStore(
      restoredTabs: [
        Self.sshTab()
      ],
      selectedTabID: "tab-1",
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-bootstrap"
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-bootstrap",
      processEnvironmentProvider: { [:] }
    )

    bootstrap.prepareExistingTerminals(in: store)
    bootstrap.prepareExistingTerminals(in: store)

    XCTAssertEqual(adapter.prepareRequests, [])
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.sshPrepareRequests.first?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.sshPrepareRequests.first?.paneIndex, 1)
    XCTAssertEqual(adapter.sshPrepareRequests.first?.argv.executable, "/bin/sh")
    XCTAssertNotNil(adapter.sshPrepareRequests.first?.ownedConnection)
    let request = adapter.sshPrepareRequests.first
    XCTAssertEqual(request?.environment["IBUDO_WORKSPACE_TAB_ID"], "tab-1")
    XCTAssertEqual(request?.environment["IBUDO_PANE_ID"], "pane-1")
    XCTAssertEqual(request?.environment["IBUDO_PANE_INDEX"], "1")
    XCTAssertNil(request?.environment[SSHRemoteCWDChannel.environmentName])
  }

  func testSSHBootstrapForwardsClientEnvironmentToCapabilityForContextlessPane() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let capabilityRuntime = RecordingBootstrapSSHRemoteCapabilityRuntime()
    let store = WorkspaceTabStore(
      restoredTabs: [Self.sshTab()],
      selectedTabID: "tab-1",
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-bootstrap"
    )
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: capabilityRuntime
    )
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-bootstrap",
      processEnvironmentProvider: {
        [
          "HOME": "/Users/client",
          "USER": "client",
          "LANG": "en_GB.UTF-8",
          "SSH_AUTH_SOCK": "/tmp/client-agent.sock",
          SSHRemoteCWDChannel.environmentName: "public-legacy-forbidden-sentinel",
          "IBUDO_WORKSPACE_TAB_ID": "spoofed-tab",
          "IBUDO_PANE_ID": "spoofed-pane",
          "IBUDO_PANE_INDEX": "99",
        ]
      }
    )

    bootstrap.prepareExistingTerminals(in: store)

    let request = try XCTUnwrap(adapter.sshPrepareRequests.first)
    XCTAssertNil(store.tabs[0].paneContents[0].terminalContext)
    XCTAssertEqual(request.environment["HOME"], "/Users/client")
    XCTAssertEqual(request.environment["USER"], "client")
    XCTAssertEqual(request.environment["LANG"], "en_GB.UTF-8")
    XCTAssertEqual(request.environment["SSH_AUTH_SOCK"], "/tmp/client-agent.sock")
    XCTAssertEqual(request.environment["IBUDO_WORKSPACE_TAB_ID"], "tab-1")
    XCTAssertEqual(request.environment["IBUDO_PANE_ID"], "pane-1")
    XCTAssertEqual(request.environment["IBUDO_PANE_INDEX"], "1")
    XCTAssertNil(request.environment[SSHRemoteCWDChannel.environmentName])
    XCTAssertEqual(capabilityRuntime.environmentSnapshot(), request.environment)
    XCTAssertFalse(
      String(describing: capabilityRuntime.environmentSnapshot()).contains(
        "public-legacy-forbidden-sentinel"
      ))
  }

  func testSSHPaneEnvironmentIncludesLocalControlIdentityAfterEndpointStartup() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let endpoint = StubLocalControlEndpoint(socketPath: "/tmp/ibudo-control.sock")
    let runtime = try Self.runtime(
      adapter: adapter,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in endpoint }
    )

    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    let result = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    guard case .succeeded(let receipt) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(receipt.actionID, "ssh.connect_profile")
    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal }
    )
    let environment = try XCTUnwrap(adapter.sshPrepareRequests.last?.environment)
    XCTAssertEqual(environment["IBUDO_SOCKET_PATH"], "/tmp/ibudo-control.sock")
    XCTAssertEqual(environment["IBUDO_APP_BOOT_ID"], runtime.localControlRuntimeIdentity.appBootID)
    XCTAssertEqual(environment["IBUDO_WORKSPACE_ID"], WorkspaceStore.defaultWorkspaceID.rawValue)
    XCTAssertEqual(environment["IBUDO_WORKSPACE_TAB_ID"], "tab-1")
    XCTAssertEqual(environment["IBUDO_PANE_ID"], sshPane.id.rawValue)
    XCTAssertEqual(environment["IBUDO_PANE_INDEX"], "\(sshPane.displayIndex)")
  }

  func testEndpointStartupFailureOmitsLocalControlIdentityFromLaterTerminalLaunch() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(
      adapter: adapter,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in
        throw LocalControlDiscoveryStore.StartupError.noUsableRuntimeDirectory
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))
    XCTAssertNil(adapter.prepareRequests.last?.environment["IBUDO_SOCKET_PATH"])
    XCTAssertNil(adapter.prepareRequests.last?.environment["IBUDO_APP_BOOT_ID"])
    XCTAssertNil(adapter.prepareRequests.last?.environment["IBUDO_WORKSPACE_ID"])
    XCTAssertEqual(adapter.prepareRequests.last?.environment["IBUDO_WORKSPACE_TAB_ID"], "tab-1")
    XCTAssertEqual(adapter.prepareRequests.last?.environment["IBUDO_PANE_ID"], "pane-2")
    XCTAssertEqual(adapter.prepareRequests.last?.environment["IBUDO_PANE_INDEX"], "2")
  }

  func testPaneFocusRoutesToPreparedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testDetachedFocusedTerminalHostDefersFocusAcrossPaneUpdates() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let firstRequest = Self.launchRequest(paneContentID: "pane-1")
    let secondRequest = Self.launchRequest(paneContentID: "pane-2")
    _ = registry.prepareLocalTerminal(firstRequest)
    _ = registry.prepareLocalTerminal(secondRequest)

    let host = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: true
    )
    XCTAssertEqual(adapter.focusedPaneContentIDs, [])

    host.update(paneContentID: "pane-1", isFocused: true)
    host.update(paneContentID: "pane-2", isFocused: true)

    XCTAssertEqual(adapter.focusedPaneContentIDs, [])
    XCTAssertEqual(adapter.blurredPaneContentIDs, [])
  }

  func testRestoredVisibleTerminalHostsRouteInactivePresentationForNonFocusedPanes() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let firstPaneID = PaneContentID("pane-1")
    let secondPaneID = PaneContentID("pane-2")
    let focusedPaneID = PaneContentID("pane-3")
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: firstPaneID))
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: secondPaneID))
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: focusedPaneID))

    _ = TerminalHostContainerView(
      registry: registry,
      paneContentID: firstPaneID,
      isFocused: false
    )
    _ = TerminalHostContainerView(
      registry: registry,
      paneContentID: secondPaneID,
      isFocused: false
    )
    _ = TerminalHostContainerView(
      registry: registry,
      paneContentID: focusedPaneID,
      isFocused: true
    )

    XCTAssertEqual(adapter.focusedPaneContentIDs, [])
    XCTAssertEqual(adapter.blurredPaneContentIDs, [firstPaneID, secondPaneID])
  }

  func testPreparePassesResolvedEffectiveTerminalConfiguration() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/Users/example",
      configResolver: { _, environment, _ in
        EffectiveTerminalConfiguration(
          contents: "font-size = 18\n",
          fingerprint: environment["IBUDO_PANE_ID"] ?? "missing",
          layerNames: ["ibudo_toml"]
        )
      }
    )

    bootstrap.prepare(
      PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .terminal,
        fallbackTitle: "Terminal 1"
      ),
      in: "tab-1"
    )

    XCTAssertEqual(
      adapter.prepareRequests.last?.effectiveConfiguration?.contents, "font-size = 18\n")
    XCTAssertEqual(adapter.prepareRequests.last?.effectiveConfiguration?.fingerprint, "pane-1")
  }

  func testObservedTerminalFocusDispatchesPaneFocusAction() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        onObservedFocus: { paneContentID in
          Self.dispatchPaneFocus(paneContentID, in: runtime)
        }
      ),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(Self.splitRight(in: runtime, surface: surface))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")

    adapter.emitFocusChange("pane-1", focused: true)

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-1")
  }

  func testPaneContentRendererAcceptsInjectedFilePreviewRenderer() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    var terminalRequests: [PaneContentRenderRequest] = []
    var filePreviewRequests: [PaneContentRenderRequest] = []
    let renderer = runtime.terminalRuntimeBootstrap.paneContentRenderer(
      renderFilePreview: { request in
        filePreviewRequests.append(request)
        return AnyView(Text("Injected runtime file preview"))
      },
      onRenderTerminal: { request in
        terminalRequests.append(request)
      }
    )
    let previewContext = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/workspace/README.md")
    )
    let previewPane = PaneContentRecord(
      id: "preview-1",
      displayIndex: 2,
      kind: .filePreview,
      filePreviewContext: previewContext,
      fallbackTitle: "Preview"
    )
    let terminalPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      fallbackTitle: "Terminal 1"
    )
    let previewRequest = PaneContentRenderRequest(
      paneContentID: previewPane.id,
      displayIndex: previewPane.displayIndex,
      title: previewPane.effectiveTitle,
      kind: previewPane.kind,
      paneContent: previewPane,
      isKeyboardFocused: false
    )
    let terminalRequest = PaneContentRenderRequest(
      paneContentID: terminalPane.id,
      displayIndex: terminalPane.displayIndex,
      title: terminalPane.effectiveTitle,
      kind: terminalPane.kind,
      paneContent: terminalPane,
      isKeyboardFocused: true
    )

    assertRenderedContentDump(
      renderer.renderFilePreview(previewRequest), contains: ["Injected runtime file preview"])
    _ = renderer.render(terminalRequest)

    XCTAssertEqual(filePreviewRequests, [previewRequest])
    XCTAssertEqual(terminalRequests, [terminalRequest])
  }

  func testTerminalHostContainerRoutesBlurWhenFocusLeavesHost() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))

    let host = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: true
    )
    host.update(paneContentID: "pane-1", isFocused: false)

    XCTAssertEqual(adapter.focusedPaneContentIDs, [])
    XCTAssertEqual(adapter.blurredPaneContentIDs, ["pane-1"])
  }

  func testTerminalHostContainerReattachesCachedHostWhenAnotherContainerStealsIt() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))

    let activeContainer = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: false
    )
    let staleContainer = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: false
    )
    let terminalHost = adapter.hostView(for: "pane-1")
    XCTAssertIdentical(terminalHost.superview, staleContainer)

    activeContainer.update(paneContentID: "pane-1", isFocused: false)

    XCTAssertIdentical(terminalHost.superview, activeContainer)
  }

  func testNewTabPreparesCreatedTerminalHandle() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    let result = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    assertSucceeded(result)
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-2")
    XCTAssertEqual(adapter.prepareRequests.last?.paneIndex, 1)
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-bootstrap")
  }

  func testWorkspaceTabSelectRoutesFocusToSelectedTerminalHandle() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2", "pane-1"])
  }

  func testWorkspaceTabNextRoutesFocusToSelectedTerminalHandle() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.workspaceTabStore.selectTab("tab-1")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2"])
  }

  func testWorkspaceTabNextClaimsSelectedSSHTerminalKeyboardOwnership() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    _ = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertEqual(context.keyboardOwnerPane?.id, sshPane.id)
    XCTAssertEqual(context.keyboardOwnerPane?.kind, .sshTerminal)
  }

  func testWorkspaceTabNextPropagatesKeyboardFocusClaimFailure() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.workspaceTabStore.selectTab("tab-1")
    let expected = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "Pane focus runtime is unavailable.",
        diagnosticCode: "missing_focus_transition_coordinator"
      ))

    let result = PaneActionHandlers.selectAdjacentTab(
      store: runtime.workspaceTabStore,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      offset: 1,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      claimPaneKeyboardFocus: { _, _, _, _ in expected }
    )

    XCTAssertEqual(result, expected)
  }

  func testWorkspaceTabGotoClaimsSelectedSSHTerminalKeyboardOwnership() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    runtime.standInSSHServer(profile: SSHProfileActionFixture.profile())
    _ = try await runtime.actionDispatcher.dispatchAsync(
      SSHProfileActionFixture.request(address: "prod"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertEqual(context.keyboardOwnerPane?.id, sshPane.id)
    XCTAssertEqual(context.keyboardOwnerPane?.kind, .sshTerminal)
  }

  static func runtime(
    adapter: RecordingBootstrapTerminalRuntimeAdapter,
    database: AppDatabase? = nil,
    configuration: ConfigurationBootstrapResult? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    defaultTerminalCWD: String = "/tmp/ibudo-bootstrap",
    localControlEndpointFactory: @escaping LocalControlEndpointFactory = { _, _, _, _, _, _, _, _ in
      nil
    }
  ) throws -> IbudoRuntime {
    let resolvedDatabase: AppDatabase
    if let database {
      resolvedDatabase = database
    } else {
      resolvedDatabase = try StorageTestFixture.migratedDatabase()
    }
    return try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: resolvedDatabase,
      runtimeTraceRecorder: runtimeTraceRecorder ?? RuntimeLaunchBootstrapTests.testTraceRecorder(),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: defaultTerminalCWD,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlEndpointFactory: localControlEndpointFactory
    )
  }

  private static func sshTab() -> WorkspaceTabRecord {
    let now = Date(timeIntervalSince1970: 1)
    return WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: now),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .sshTerminal,
          sshTerminalContext: SSHTerminalPaneContext(
            launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")
          ),
          fallbackTitle: "ssh prod"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1"
      ),
      createdAt: now,
      updatedAt: now
    )
  }

  static func launchRequest(
    paneContentID: PaneContentID
  ) -> LocalTerminalLaunchRequest {
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneContentID,
      paneIndex: 1,
      requestedCWD: "/tmp/ibudo-bootstrap"
    )
  }

  static func restoredWorkspace(
    id: WorkspaceID,
    selectedTabID: WorkspaceTabID,
    tabs: [WorkspaceTabRecord]
  ) -> RestoredWorkspaceRecord {
    RestoredWorkspaceRecord(
      id: id,
      displayIndex: id == WorkspaceStore.defaultWorkspaceID ? 1 : 2,
      name: id == WorkspaceStore.defaultWorkspaceID ? "base" : "Secondary",
      isDefault: id == WorkspaceStore.defaultWorkspaceID,
      selectedTabID: selectedTabID,
      tabs: tabs,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now
    )
  }

  static func restoredTab(
    id: WorkspaceTabID,
    panes: [PaneContentRecord]
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: id,
      displayIndex: 1,
      fallbackTitle: "Restored",
      layoutState: SessionRestoreFixture.layoutState(
        paneIDs: panes.map(\.id),
        slotIDs: panes.map { "slot-\($0.id.rawValue)" }
      ),
      paneContents: panes,
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: panes.first?.id,
        lastFocusedTerminalLikePaneContentID: panes.first?.id,
        focusHistory: panes.first.map { [$0.id] } ?? []
      ),
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now
    )
  }

  static func restoredPane(
    id: PaneContentID,
    displayIndex: Int,
    requestedCWD: String,
    environmentOverrides: [String: String] = [:],
    profileID: String? = nil
  ) -> PaneContentRecord {
    PaneContentRecord(
      id: id,
      displayIndex: displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: requestedCWD,
        reportedCWD: nil,
        environmentOverrides: environmentOverrides,
        terminalProfileID: profileID,
        startupIntent: .localShell
      ),
      fallbackTitle: "Terminal \(displayIndex)"
    )
  }

  private static func dispatchPaneFocus(_ paneContentID: PaneContentID, in runtime: IbudoRuntime) {
    guard
      let tabID = runtime.workspaceTabStore.tabs.first(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      })?.id
    else {
      XCTFail("Expected pane content to belong to a workspace tab.")
      return
    }

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(tabID.rawValue),
          "pane_id": .string(paneContentID.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
  }

  static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-bootstrap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

}

final class RuntimeTraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  func enqueue(_ line: String) {
    lock.lock()
    lines.append(line)
    lock.unlock()
  }

  func record(named name: String) throws -> [String: Any]? {
    try records().first { $0["name"] as? String == name }
  }

  func records() throws -> [[String: Any]] {
    lock.lock()
    let snapshot = lines
    lock.unlock()

    return try snapshot.map { line in
      let data = try XCTUnwrap(line.data(using: .utf8))
      return try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
      )
    }
  }

  func records(named name: String) throws -> [[String: Any]] {
    try records().filter { $0["name"] as? String == name }
  }
}

private final class StubLocalControlEndpoint: LocalControlEndpointLifecycle {
  let socketPath: String
  private(set) var didStop = false

  init(socketPath: String) {
    self.socketPath = socketPath
  }

  func stop() {
    didStop = true
  }
}

private final class RecordingBootstrapSSHRemoteCapabilityRuntime:
  SSHRemoteCapabilityRuntimeManaging, @unchecked Sendable
{
  private let lock = NSLock()
  private var environment: [String: String]?

  func start(
    paneContentID _: PaneContentID,
    generation _: SSHCapabilityConnectionGeneration,
    launchIdentity _: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler _: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler _: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    lock.withLock {
      self.environment = environment
    }
  }

  func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot {
    SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
  }

  func environmentSnapshot() -> [String: String]? {
    lock.withLock { environment }
  }
}

@MainActor
final class RecordingBootstrapTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalRenderingVisibilityAdapter,
  TerminalObservedFocusReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  private(set) var renderingVisibility: [PaneContentID: Bool] = [:]

  func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID) {
    renderingVisibility[paneContentID] = visible
  }
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var sshPrepareCalledOnMainThread = false
  private var environmentKeys: [PaneContentID: [String]] = [:]
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var blurredPaneContentIDs: [PaneContentID] = []
  private(set) var resizeRequests: [BootstrapResizeRequest] = []
  var prepareResult: TerminalAdapterPrepareResult?
  var observedFocusHandler: TerminalObservedFocusHandler?
  var workingDirectoryHandler: (@MainActor (PaneContentID, String) -> Void)?
  var metadataHandler: TerminalMetadataHandler?

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    environmentKeys[request.paneContentID] = request.environment.keys.sorted()
    return prepareResult ?? .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareCalledOnMainThread = Thread.isMainThread
    sshPrepareRequests.append(request)
    return prepareResult ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    resizeRequests.append(.init(paneContentID: paneContentID, size: size, scale: scale))
  }

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let keys = environmentKeys[paneContentID] else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: .running,
      environmentKeys: keys
    )
  }

  func emitFocusChange(_ paneContentID: PaneContentID, focused: Bool) {
    observedFocusHandler?(paneContentID, focused)
  }

  func emitWorkingDirectory(_ paneContentID: PaneContentID, cwd: String) {
    metadataHandler?(paneContentID, .workingDirectory(cwd))
  }
}

struct BootstrapResizeRequest: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}

@MainActor
private func assertRenderedContentDump(
  _ content: AnyView,
  contains expectedFragments: [String],
  file: StaticString = #filePath,
  line: UInt = #line
) {
  let output = String(reflecting: content)

  for fragment in expectedFragments {
    XCTAssertTrue(
      output.contains(fragment),
      "Expected rendered content dump to contain \(fragment):\n\(output)",
      file: file,
      line: line
    )
  }
}
