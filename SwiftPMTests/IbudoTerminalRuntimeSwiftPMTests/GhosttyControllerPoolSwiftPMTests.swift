import AppKit
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyControllerPoolSwiftPMTests {
  private func configuration(_ contents: String) -> EffectiveTerminalConfiguration {
    EffectiveTerminalConfiguration(contents: contents, fingerprint: contents, layerNames: ["test"])
  }

  private func prepare(
    _ adapter: GhosttyTerminalRuntimeAdapter, _ id: String, _ contents: String
  ) {
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab",paneContentID: PaneContentID(id), paneIndex: 0,
        requestedCWD: "/tmp", effectiveConfiguration: configuration(contents)))
  }

  @Test func panesWithOneConfigurationShareOneController() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    for id in ["a", "b", "c"] { prepare(adapter, id, "font-size = 13\n") }

    #expect(adapter.controllerPool.createdControllerCount == 1)
    #expect(adapter.handles["a"]?.viewState.controller === adapter.handles["c"]?.viewState.controller)
  }

  @Test func distinctConfigurationsGetDistinctControllers() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    prepare(adapter, "a", "font-size = 13\n")
    prepare(adapter, "b", "font-size = 15\n")

    #expect(adapter.controllerPool.createdControllerCount == 2)
    #expect(adapter.handles["a"]?.viewState.controller !== adapter.handles["b"]?.viewState.controller)
  }

  @Test func localPanesWithDifferingEnvironmentsShareOneControllerAndSnapshot() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") })
    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
    let before = GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil, shouldReadImportedGhosttyConfig: false,
        explicitIbudoOverrides: [.fontSize(13)], appearanceOverrides: [.fontSize(14)]))

    for (index, id) in ["a", "b", "c"].enumerated() {
      _ = adapter.prepare(
        LocalTerminalLaunchRequest(
          workspaceTabID: "tab", paneContentID: PaneContentID(id), paneIndex: index,
          requestedCWD: "/tmp",
          environment: ["SHELL": "/bin/zsh", "IBUDO_PANE_ID": id, "IBUDO_PANE_INDEX": "\(index)"],
          effectiveConfiguration: rendered, workspaceID: "ws"))
    }

    #expect(adapter.controllerPool.createdControllerCount == 1)
    #expect(GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount == before + 1)
    _ = GhosttyTerminalRuntimeAdapter.resolveColors(for: rendered)
    #expect(GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount == before + 1)
    #expect(adapter.debugRenderedConfiguration(for: "a")?.contains("env = IBUDO_") == false)
  }

  @Test func lastDestroyedPaneRetiresTheController() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    prepare(adapter, "a", "font-size = 13\n")
    prepare(adapter, "b", "font-size = 13\n")

    adapter.destroy("a")
    #expect(adapter.controllerPool.liveControllerCount == 1)
    adapter.destroy("b")
    #expect(adapter.controllerPool.liveControllerCount == 0)

    prepare(adapter, "c", "font-size = 13\n")
    #expect(adapter.controllerPool.createdControllerCount == 2)
  }

  @Test func reloadReachesGhosttyOncePerBatchAndUpdatesEveryPane() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    for id in ["a", "b", "c"] { prepare(adapter, id, "font-size = 13\n") }
    let reloaded = configuration("font-size = 17\n")

    for id in ["a", "b", "c"] {
      let result = adapter.reloadConfiguration(reloaded, for: PaneContentID(id), source: .explicitAction)
      #expect(result == .applied(PaneContentID(id), fingerprint: reloaded.fingerprint))
    }

    #expect(adapter.controllerPool.appliedReloadCount == 1)
    for id in ["a", "b", "c"] {
      #expect(adapter.debugRenderedConfiguration(for: PaneContentID(id))?.contains("font-size = 17") == true)
    }
    // A pane opened afterwards joins the reloaded controller.
    prepare(adapter, "d", "font-size = 17\n")
    #expect(adapter.controllerPool.createdControllerCount == 1)
  }

  @Test func conflictingTurnReloadSplitsPaneOntoDistinctController() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    prepare(adapter, "a", "font-size = 13\n")
    prepare(adapter, "b", "font-size = 13\n")
    #expect(adapter.handles["a"]?.viewState.controller === adapter.handles["b"]?.viewState.controller)

    let configA = configuration("font-size = 16\n")
    let configB = configuration("font-size = 20\n")
    #expect(adapter.reloadConfiguration(configA, for: "a", source: .explicitAction)
      == .applied("a", fingerprint: configA.fingerprint))
    #expect(adapter.reloadConfiguration(configB, for: "b", source: .explicitAction)
      == .applied("b", fingerprint: configB.fingerprint))

    #expect(adapter.handles["a"]?.viewState.controller !== adapter.handles["b"]?.viewState.controller)
    #expect(adapter.debugRenderedConfiguration(for: "a")?.contains("font-size = 16") == true)
    #expect(adapter.debugRenderedConfiguration(for: "b")?.contains("font-size = 20") == true)
    #expect(adapter.controllerPool.liveControllerCount == 2)
  }

  @Test func resolvedSnapshotIsCachedUntilInvalidated() {
    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
    let config = configuration("font-size = 19\n")
    let before = GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount

    _ = GhosttyTerminalRuntimeAdapter.resolveHostConfiguration(for: config)
    _ = GhosttyTerminalRuntimeAdapter.resolveColors(for: config)
    #expect(GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount == before + 1)

    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
    _ = GhosttyTerminalRuntimeAdapter.resolveColors(for: config)
    #expect(GhosttyTerminalRuntimeAdapter.resolvedSnapshotMissCount == before + 2)
  }
}
