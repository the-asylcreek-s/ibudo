import Foundation
import IbudoCore
import Testing

@_spi(TerminalContextProviderWriters) @testable import IbudoPaneRuntime

extension TerminalContextResolverSwiftPMTests {
  @Test func testProviderGenerationChangesOnMutation() {
    var providers = TerminalContextProviderStore()
    let firstGeneration = providers.generation

    let firstSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    providers.setTmuxProvider(
      freshTmuxProvider(activePaneCWD: "/tmux"),
      for: "pane-1"
    )
    let secondGeneration = providers.generation
    let secondSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    providers.removeProviders(for: "pane-1")
    let thirdSnapshot = TerminalContextResolver.resolve(
      pane: terminalPane(id: "pane-1", requestedCWD: "/requested"),
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      providers: providers.snapshot(),
      now: now
    )

    #expect(firstGeneration != secondGeneration)
    #expect(secondGeneration != providers.generation)
    expectEqual(firstSnapshot.providerGeneration, firstGeneration)
    expectEqual(secondSnapshot.providerGeneration, secondGeneration)
    expectEqual(thirdSnapshot.providerGeneration, providers.generation)
  }

  @Test func testNvimRegistrationUpdateHeartbeatAndUnregisterAdvanceGenerationByInstance() {
    var providers = TerminalContextProviderStore()
    let firstGeneration = providers.generation

    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        currentFilePath: "/nvim/main.swift",
        bufferFilePaths: ["/nvim/main.swift"],
        rpcAddress: "unix:///tmp/nvim.sock",
        supportedOpenModes: [.currentWindow],
        nvimCapabilities: [.openFileInCurrentWindow],
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970,
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    let registrationGeneration = providers.generation

    providers.recordNvimUpdate(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim-updated",
        instanceID: "nvim-1",
        currentFilePath: "/nvim-updated/app.swift",
        bufferFilePaths: ["/nvim-updated/app.swift", "/nvim-updated/package.swift"],
        rpcAddress: "unix:///tmp/nvim-updated.sock",
        supportedOpenModes: [.verticalSplit],
        nvimCapabilities: [.openFileInVerticalSplit],
        lastSeenAt: now.addingTimeInterval(1),
        staleAfter: now.addingTimeInterval(16).timeIntervalSince1970,
        capabilities: [.reportFocusedFile]
      ),
      for: "pane-1"
    )
    let updateGeneration = providers.generation

    providers.recordNvimHeartbeat(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      lastSeenAt: now.addingTimeInterval(2),
      receivedAt: now.addingTimeInterval(2),
      staleAfter: now.addingTimeInterval(17).timeIntervalSince1970,
      for: "pane-1"
    )
    let freshHeartbeatGeneration = providers.generation

    providers.unregisterNvimProvider(surfaceIdentity: .local, instanceID: "other", for: "pane-1")
    let mismatchUnregisterGeneration = providers.generation

    providers.unregisterNvimProvider(
      surfaceIdentity: .local,
      instanceID: "nvim-1",
      for: "pane-1"
    )

    #expect(firstGeneration != registrationGeneration)
    #expect(registrationGeneration != updateGeneration)
    expectEqual(freshHeartbeatGeneration, updateGeneration)
    expectEqual(mismatchUnregisterGeneration, updateGeneration)
    #expect(providers.generation != mismatchUnregisterGeneration)
    expectEqual(providers.snapshot().nvimProvider(for: "pane-1").status, .notRegistered)
  }

  @Test func testNvimRegistrationReplacesOwnerOfSameLocalSurface() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/first",
        instanceID: "nvim-1",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/second",
        instanceID: "nvim-2",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    let provider = storedNvimProvider(in: providers)
    expectEqual(provider.instanceID, "nvim-2")
    expectEqual(provider.workingDirectory, "/second")
  }

  @Test func testNvimUpdateWithMismatchedInstanceLeavesProviderAndGenerationUnchanged() {
    var providers = TerminalContextProviderStore()
    providers.recordNvimRegistration(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/first",
        instanceID: "nvim-1",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )
    let generation = providers.generation
    let recordedProvider = storedNvimProvider(in: providers)

    providers.recordNvimUpdate(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/second",
        instanceID: "nvim-2",
        staleAfter: now.addingTimeInterval(15).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    expectEqual(providers.generation, generation)
    expectEqual(storedNvimProvider(in: providers), recordedProvider)
  }
}
