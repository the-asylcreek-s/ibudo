import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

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

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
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

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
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
    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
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
      defaultTerminalCWD: "/tmp/ibudo-bootstrap"
    )

    bootstrap.prepareExistingTerminals(in: store)
    bootstrap.prepareExistingTerminals(in: store)

    XCTAssertEqual(adapter.prepareRequests, [])
    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.sshPrepareRequests.first?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.sshPrepareRequests.first?.paneIndex, 1)
    XCTAssertEqual(adapter.sshPrepareRequests.first?.argv.executable, "/usr/bin/ssh")
    XCTAssertEqual(adapter.sshPrepareRequests.first?.argv.arguments, ["prod"])
    XCTAssertEqual(
      adapter.sshPrepareRequests.first?.environment,
      [
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": "pane-1",
        "IBUDO_PANE_INDEX": "1",
      ]
    )
  }

  func testSSHPaneEnvironmentIncludesLocalControlIdentityAfterEndpointStartup() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let endpoint = StubLocalControlEndpoint(socketPath: "/tmp/ibudo-control.sock")
    let runtime = try Self.runtime(
      adapter: adapter,
      localControlEndpointFactory: { _, _, _, _, _, _, _, _ in endpoint }
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("prod")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.new_pane")))
    let sshPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .sshTerminal }
    )
    XCTAssertEqual(
      adapter.sshPrepareRequests.last?.environment,
      [
        "IBUDO_SOCKET_PATH": "/tmp/ibudo-control.sock",
        "IBUDO_APP_BOOT_ID": runtime.localControlRuntimeIdentity.appBootID,
        "IBUDO_WORKSPACE_ID": WorkspaceStore.defaultWorkspaceID.rawValue,
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": sshPane.id.rawValue,
        "IBUDO_PANE_INDEX": "\(sshPane.displayIndex)",
      ]
    )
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

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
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
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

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
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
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

  func testNewTabPreparesCreatedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-2")
    XCTAssertEqual(adapter.prepareRequests.last?.paneIndex, 1)
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-bootstrap")
  }

  func testWorkspaceTabSelectRoutesFocusToSelectedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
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

  func testWorkspaceTabNextRoutesFocusToSelectedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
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

  func testWorkspaceTabNextClaimsSelectedSSHTerminalKeyboardOwnership() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("prod")]),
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

  func testWorkspaceTabNextPropagatesKeyboardFocusClaimFailure() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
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

  func testWorkspaceTabGotoClaimsSelectedSSHTerminalKeyboardOwnership() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.new_pane", payload: ["host": .string("prod")]),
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

  func testWorkspaceTabGotoPropagatesKeyboardFocusClaimFailure() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let expected = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "Pane focus runtime is unavailable.",
        diagnosticCode: "missing_focus_transition_coordinator"
      ))

    let result = PaneActionHandlers.selectIndexedTab(
      store: runtime.workspaceTabStore,
      request: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      claimPaneKeyboardFocus: { _, _, _, _ in expected }
    )

    XCTAssertEqual(result, expected)
  }

  func testInvalidInheritedCWDUsesDefaultBeforeLaunchAndRecordsRedactedWarning() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let lines = RuntimeTraceLineSink()
    let defaultCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: defaultCWD) }
    let invalidCWD = "/tmp/ibudo-GITHUB_TOKEN=secret-missing"
    let runtime = try Self.runtime(
      adapter: adapter,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      defaultTerminalCWD: defaultCWD.path
    )
    _ = runtime.workspaceTabStore.replacePaneContent(
      "pane-1",
      with: PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: invalidCWD),
        fallbackTitle: "Terminal 1"
      ),
      in: "tab-1"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(adapter.prepareRequests.last?.paneContentID, "pane-2")
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, defaultCWD.path)

    let warning = try XCTUnwrap(lines.record(named: "terminal.cwd.invalid_fallback"))
    let attributes = try XCTUnwrap(warning["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-2")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-2")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "invalid_inherited_cwd")
    XCTAssertNil(attributes["requested_cwd"])
    XCTAssertNil(attributes["environment"])
    XCTAssertFalse(String(describing: warning).contains("GITHUB_TOKEN=secret"))
  }

  func testTerminalRuntimeTracesIncludeStableIDsAndSanitizedCWD() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let lines = RuntimeTraceLineSink()
    _ = try Self.runtime(
      adapter: adapter,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    let record = try XCTUnwrap(lines.record(named: "terminal.lifecycle.surface_created"))
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])

    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-1")
    XCTAssertEqual(attributes["requested_cwd"] as? String, "/tmp/ibudo-bootstrap")
    XCTAssertEqual(attributes["terminal_state"] as? String, "running")
    XCTAssertNil(attributes["terminal_output"])
    XCTAssertNil(attributes["byte_stream"])
    XCTAssertNil(attributes["environment"])
    XCTAssertNil(attributes["GITHUB_TOKEN"])
  }

  func testTerminalSurfaceFailureRecordsLowVolumeActivityEvent() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    adapter.prepareResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: "pane-1")
    )
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    _ = try Self.runtime(
      adapter: adapter,
      database: database,
      activityEventStore: activityEventStore
    )

    let event = try XCTUnwrap(try activityEventStore.recent(limit: 1).first?.draft)

    XCTAssertEqual(event.category, .terminal)
    XCTAssertEqual(event.eventType, "terminal.surface.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.cwd, "/tmp/ibudo-bootstrap")
    XCTAssertNil(event.metadata["terminal_output"])
    XCTAssertNil(event.metadata["byte_stream"])
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["GITHUB_TOKEN"])
  }

  func testRestoredTerminalLaunchUsesHydratedCWDAndFallsBackWhenInvalid() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let defaultCWD = try Self.temporaryDirectory()
    let restoredCWD = defaultCWD.appendingPathComponent("restored")
    try FileManager.default.createDirectory(at: restoredCWD, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: defaultCWD) }
    let lines = RuntimeTraceLineSink()
    let activityEventStore = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: defaultCWD.path,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore,
      cwdResolver: TerminalLaunchCWDResolver(
        defaultTerminalCWD: defaultCWD.path,
        warningRecorder: { warning in
          TerminalRuntimeBootstrap.recordTraceEvent(
            TerminalRuntimeTraceEvent(
              name: "terminal.cwd.invalid_fallback",
              workspaceTabID: warning.workspaceTabID,
              paneContentID: warning.paneContentID,
              requestedCWD: nil,
              state: .recorded,
              metadataAttributes: ["diagnostic.code": warning.diagnosticCode]
            ),
            runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
            activityEventStore: activityEventStore
          )
        }
      )
    )
    let allowedPaneIDs: Set<PaneContentID> = ["pane-restored-valid", "pane-restored-invalid"]
    let workspaces = [
      Self.restoredWorkspace(
        id: "base",
        selectedTabID: "tab-restored-a",
        tabs: [
          Self.restoredTab(
            id: "tab-restored-a",
            panes: [
              Self.restoredPane(
                id: "pane-restored-valid",
                displayIndex: 1,
                requestedCWD: restoredCWD.path,
                environmentOverrides: ["CUSTOM_VALUE": "restored"],
                profileID: "profile-saved"
              ),
              Self.restoredPane(
                id: "pane-restored-omitted",
                displayIndex: 2,
                requestedCWD: restoredCWD.path
              ),
            ])
        ]),
      Self.restoredWorkspace(
        id: "workspace-secondary",
        selectedTabID: "tab-restored-b",
        tabs: [
          Self.restoredTab(
            id: "tab-restored-b",
            panes: [
              Self.restoredPane(
                id: "pane-restored-invalid",
                displayIndex: 1,
                requestedCWD: "relative/path",
                environmentOverrides: ["SAFE_FLAG": "1"],
                profileID: "profile-invalid"
              )
            ])
        ]),
    ]

    bootstrap.prepareRestoredLocalTerminals(
      in: workspaces,
      restoredTerminalPaneIDs: allowedPaneIDs
    )
    bootstrap.prepareRestoredLocalTerminals(
      in: workspaces,
      restoredTerminalPaneIDs: allowedPaneIDs
    )

    XCTAssertEqual(
      adapter.prepareRequests.map(\.paneContentID),
      ["pane-restored-valid", "pane-restored-invalid"])
    XCTAssertEqual(adapter.prepareRequests[0].workspaceTabID, "tab-restored-a")
    XCTAssertEqual(adapter.prepareRequests[0].requestedCWD, restoredCWD.path)
    XCTAssertEqual(adapter.prepareRequests[0].profileID, "profile-saved")
    XCTAssertEqual(adapter.prepareRequests[0].environment["CUSTOM_VALUE"], "restored")
    XCTAssertEqual(
      adapter.prepareRequests[0].environment["IBUDO_WORKSPACE_TAB_ID"], "tab-restored-a")
    XCTAssertEqual(adapter.prepareRequests[1].workspaceTabID, "tab-restored-b")
    XCTAssertEqual(adapter.prepareRequests[1].requestedCWD, defaultCWD.path)
    XCTAssertEqual(adapter.prepareRequests[1].profileID, "profile-invalid")
    XCTAssertEqual(adapter.prepareRequests[1].environment["SAFE_FLAG"], "1")
    XCTAssertNil(registry.debugSnapshot(for: "pane-restored-omitted"))
    XCTAssertEqual(
      registry.debugSnapshot(for: "pane-restored-valid")?.requestedCWD, restoredCWD.path)
    XCTAssertEqual(
      registry.debugSnapshot(for: "pane-restored-valid")?.environmentKeys.sorted(),
      [
        "CUSTOM_VALUE",
        "IBUDO_PANE_ID",
        "IBUDO_PANE_INDEX",
        "IBUDO_WORKSPACE_TAB_ID",
      ])
    XCTAssertEqual(
      registry.debugSnapshot(for: "pane-restored-invalid")?.requestedCWD, defaultCWD.path)
    let fallback = try XCTUnwrap(lines.record(named: "terminal.cwd.invalid_fallback"))
    let attributes = try XCTUnwrap(fallback["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-restored-b")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-restored-invalid")
    XCTAssertNil(attributes["environment"])

    let restoreFallback = try XCTUnwrap(lines.record(named: "terminal.restore.cwd_fallback"))
    let restoreFallbackAttributes = try XCTUnwrap(restoreFallback["attributes"] as? [String: Any])
    XCTAssertEqual(restoreFallbackAttributes["workspace_tab_id"] as? String, "tab-restored-b")
    XCTAssertEqual(restoreFallbackAttributes["pane_content_id"] as? String, "pane-restored-invalid")
    XCTAssertEqual(restoreFallbackAttributes["effective_cwd"] as? String, defaultCWD.path)
    XCTAssertNil(restoreFallbackAttributes["environment"])

    let launchRecords = try lines.records(named: "terminal.restore.launch")
    XCTAssertEqual(launchRecords.count, 2)
    XCTAssertFalse(String(describing: launchRecords).contains("CUSTOM_VALUE"))
    XCTAssertFalse(String(describing: launchRecords).contains("SAFE_FLAG"))

    let event = try XCTUnwrap(try activityEventStore.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.eventType, "terminal.restore.cwd_fallback")
    XCTAssertEqual(event.context.workspaceTabID, "tab-restored-b")
    XCTAssertEqual(event.context.paneID, "pane-restored-invalid")
    XCTAssertEqual(event.context.cwd, defaultCWD.path)
    XCTAssertNil(event.metadata["environment"])
  }

  func testRestoredLaunchDiagnosticsDoNotIncludeRawEnvironmentOrCommandText() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    adapter.prepareResult = .failed(
      TerminalRuntimeFailure(
        code: .terminalRuntimeUnavailable,
        paneContentID: "pane-restored-secret"
      )
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let lines = RuntimeTraceLineSink()
    let activityEventStore = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore
    )

    bootstrap.prepareRestoredLocalTerminals(
      in: [
        Self.restoredWorkspace(
          id: "base",
          selectedTabID: "tab-restored",
          tabs: [
            Self.restoredTab(
              id: "tab-restored",
              panes: [
                Self.restoredPane(
                  id: "pane-restored-secret",
                  displayIndex: 1,
                  requestedCWD: "/Users/example",
                  environmentOverrides: [
                    "SAFE_FLAG": "1",
                    "SECRET_TOKEN": "raw-secret",
                  ],
                  profileID: "profile-restored"
                )
              ])
          ])
      ],
      restoredTerminalPaneIDs: ["pane-restored-secret"]
    )

    let launchFailure = try XCTUnwrap(lines.record(named: "terminal.restore.launch_failed"))
    let attributes = try XCTUnwrap(launchFailure["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-restored")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-restored-secret")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "terminalRuntimeUnavailable")
    XCTAssertNil(attributes["environment"])
    XCTAssertNil(attributes["command_text"])
    XCTAssertFalse(String(describing: launchFailure).contains("raw-secret"))
    XCTAssertFalse(String(describing: launchFailure).contains("SECRET_TOKEN"))

    let event = try XCTUnwrap(try activityEventStore.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.eventType, "terminal.restore.launch.failed")
    XCTAssertEqual(event.context.workspaceTabID, "tab-restored")
    XCTAssertEqual(event.context.paneID, "pane-restored-secret")
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["command_text"])
    XCTAssertNil(event.metadata["SECRET_TOKEN"])
  }

  func testRestoredLaunchTracesDoNotRequireActivityEventStore() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let lines = RuntimeTraceLineSink()
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    bootstrap.prepareRestoredLocalTerminals(
      in: [
        Self.restoredWorkspace(
          id: "base",
          selectedTabID: "tab-restored",
          tabs: [
            Self.restoredTab(
              id: "tab-restored",
              panes: [
                Self.restoredPane(
                  id: "pane-restored",
                  displayIndex: 1,
                  requestedCWD: "relative/path"
                )
              ])
          ])
      ],
      restoredTerminalPaneIDs: ["pane-restored"]
    )

    XCTAssertNotNil(try lines.record(named: "terminal.restore.cwd_fallback"))
    XCTAssertNotNil(try lines.record(named: "terminal.restore.launch"))
  }

  func testTerminalHostContainerSwapsHostedViewWhenPaneContentIDChanges() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let firstPaneID = PaneContentID("pane-1")
    let secondPaneID = PaneContentID("pane-2")

    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: firstPaneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )
    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: secondPaneID,
        paneIndex: 2,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )

    let container = TerminalHostContainerView(
      registry: runtime.terminalRuntimeRegistry,
      paneContentID: firstPaneID,
      isFocused: false
    )
    let firstHostedView = adapter.hostView(for: firstPaneID)

    XCTAssertIdentical(container.subviews.first, firstHostedView)

    container.update(paneContentID: secondPaneID, isFocused: false)

    XCTAssertIdentical(container.subviews.first, adapter.hostView(for: secondPaneID))
    XCTAssertNotIdentical(container.subviews.first, firstHostedView)
    XCTAssertNil(firstHostedView.superview)
  }

  func testTerminalHostContainerRoutesResizeThroughRegistry() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let paneContentID = PaneContentID("pane-1")

    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneContentID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )
    let container = TerminalHostContainerView(
      registry: runtime.terminalRuntimeRegistry,
      paneContentID: paneContentID,
      isFocused: false
    )

    container.setFrameSize(NSSize(width: 640, height: 480))

    XCTAssertEqual(adapter.resizeRequests.last?.paneContentID, paneContentID)
    XCTAssertEqual(adapter.resizeRequests.last?.size, CGSize(width: 640, height: 480))
  }

  func testTerminalHostRepairReattachesDetachedVisibleHostWithoutStealingFocus() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let repairCoordinator = TerminalHostRepairCoordinator()
    let firstPaneID = PaneContentID("pane-1")
    let secondPaneID = PaneContentID("pane-2")
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: firstPaneID))
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: secondPaneID))

    let visibleContainer = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: firstPaneID,
      isFocused: false
    )
    visibleContainer.setFrameSize(NSSize(width: 640, height: 480))
    _ = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: firstPaneID,
      isFocused: false
    )
    let focusedContainer = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: secondPaneID,
      isFocused: true
    )
    focusedContainer.setFrameSize(NSSize(width: 800, height: 600))
    let firstHost = adapter.hostView(for: firstPaneID)
    XCTAssertNotIdentical(firstHost.superview, visibleContainer)

    repairCoordinator.repairVisibleHosts(
      [
        PaneContentRenderRequest(
          paneContentID: firstPaneID,
          displayIndex: 1,
          title: "Terminal 1",
          kind: .terminal,
          paneContent: PaneContentRecord(
            id: firstPaneID,
            displayIndex: 1,
            kind: .terminal,
            fallbackTitle: "Terminal 1"
          ),
          isKeyboardFocused: false
        ),
        PaneContentRenderRequest(
          paneContentID: secondPaneID,
          displayIndex: 2,
          title: "Terminal 2",
          kind: .terminal,
          paneContent: PaneContentRecord(
            id: secondPaneID,
            displayIndex: 2,
            kind: .terminal,
            fallbackTitle: "Terminal 2"
          ),
          isKeyboardFocused: true
        ),
      ])

    XCTAssertIdentical(firstHost.superview, visibleContainer)
    XCTAssertEqual(adapter.focusedPaneContentIDs, [])
    XCTAssertEqual(
      adapter.resizeRequests.filter { $0.paneContentID == firstPaneID }.last?.size,
      CGSize(width: 640, height: 480)
    )
  }

  private static func runtime(
    adapter: RecordingBootstrapTerminalRuntimeAdapter,
    database: AppDatabase? = nil,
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
      configuration: nil,
      database: resolvedDatabase,
      runtimeTraceRecorder: runtimeTraceRecorder ?? RuntimeLaunchBootstrapTests.testTraceRecorder(),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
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
            hostIntent: SSHHostIntent(rawHost: "prod")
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

  private static func launchRequest(
    paneContentID: PaneContentID
  ) -> LocalTerminalLaunchRequest {
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneContentID,
      paneIndex: 1,
      requestedCWD: "/tmp/ibudo-bootstrap"
    )
  }

  private static func restoredWorkspace(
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

  private static func restoredTab(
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

  private static func restoredPane(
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

  private static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-bootstrap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

private final class RuntimeTraceLineSink: @unchecked Sendable {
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

@MainActor
private final class RecordingBootstrapTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalObservedFocusReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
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

private struct BootstrapResizeRequest: Equatable {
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
