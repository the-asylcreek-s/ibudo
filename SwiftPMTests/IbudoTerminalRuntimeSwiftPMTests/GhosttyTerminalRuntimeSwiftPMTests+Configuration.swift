import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension GhosttyTerminalRuntimeSPMTests {
  @Test func testSSHRemoteCWDChannelStaysOutOfRealChildAndGhosttyFacts() async throws {
    let executable = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    try Data("#!/bin/sh\ntest -z \"$IBUDO_REMOTE_CWD_CHANNEL\"\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    defer { try? FileManager.default.removeItem(at: executable) }
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-real-private-cwd-channel")
    let staleChannel = "stale-caller-channel-real-pty"
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in reports.append(report) }

    _ = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: "tab-ssh-real-private-cwd-channel",
        paneContentID: paneID,
        paneIndex: 0,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        argv: SSHInvocation(executable: executable.path, arguments: []),
        environment: [
          "VISIBLE_CALLER_VALUE": "visible",
          SSHRemoteCWDChannel.environmentName: staleChannel,
        ]
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(await waitUntil { !reports.isEmpty })

    #expect(reports.first?.status == .exited(code: 0))
    let renderedConfiguration = try #require(adapter.debugRenderedConfiguration(for: paneID))
    #expect(!renderedConfiguration.contains(staleChannel))
    #expect(!renderedConfiguration.contains(SSHRemoteCWDChannel.environmentName))
    #expect(
      adapter.debugSnapshot(for: paneID)?.environmentKeys == ["VISIBLE_CALLER_VALUE"]
    )
  }

  @Test func testSSHRemoteCWDChannelStaysOutOfGhosttyConfigurationAndDebugFacts() throws {
    let factory = RecordingSSHTerminalSessionFactory()
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath, sshSessionFactory: factory)
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-private-cwd-channel")
    let pathSentinel = "/SSH_GHOSTTY_REMOTE_CWD_PATH_SENTINEL"
    let sessionSentinel = "SSH_GHOSTTY_REMOTE_CWD_SESSION_SENTINEL"
    let reporterSentinel = try SSHRemoteCWDReporterInstanceID(
      "SSH_GHOSTTY_REMOTE_CWD_REPORTER_SENTINEL")
    let profileID = try #require(UUID(uuidString: "a11ce000-0000-4000-8000-000000000003"))
    let profile = try SSHProfileEditableDraft(
      displayName: "SSH_GHOSTTY_PROFILE_TITLE_SENTINEL",
      address: "ssh-ghostty-host-sentinel.invalid",
      username: "ssh-ghostty-user-sentinel"
    ).makeProfile(id: profileID, createdAt: .distantPast, updatedAt: .distantPast)
    let launchIdentity = try SSHPaneLaunchIdentity(profile: profile)
    let request = SSHTerminalPreparationRequest(
      workspaceTabID: "tab-ssh-private-cwd-channel",
      paneContentID: paneID,
      paneIndex: 0,
      launchIdentity: launchIdentity,
      argv: try SSHArgvBuilder().buildInvocation(
        for: launchIdentity
      ),
      environment: [
        "VISIBLE_CALLER_VALUE": "visible",
        SSHRemoteCWDChannel.environmentName: "stale-caller-channel-recorded",
      ]
    )

    _ = registry.prepareSSHTerminal(request)
    adapter.terminalDidAttachSurface(paneID)

    let launch = try #require(factory.startRequests.first)
    #expect(launch.childEnvironment[SSHRemoteCWDChannel.environmentName] == nil)
    let channel = try #require(registry.sshRemoteCWDBindings[paneID]?.channel)
    let encodedChannel = channel.environmentValue
    let capabilityGeneration = SSHCapabilityConnectionGeneration()
    var capability = SSHRemoteCapabilitySnapshot(
      paneContentID: paneID,
      generation: capabilityGeneration
    )
    for event in [
      SSHRemoteCapabilityEvent.evaluationStarted(
        paneContentID: paneID, generation: capabilityGeneration),
      .probeStarted(paneContentID: paneID, generation: capabilityGeneration),
      .bootstrapStarted(paneContentID: paneID, generation: capabilityGeneration),
      .helperStartBegan(paneContentID: paneID, generation: capabilityGeneration),
    ] {
      capability = try #require(SSHRemoteCapabilityReducer.reduce(capability, event: event))
    }
    capability = try #require(
      SSHRemoteCapabilityReducer.reduce(
        capability,
        event: .becameReady(
          paneContentID: paneID,
          generation: capabilityGeneration,
          sessionID: sessionSentinel,
          summary: try SSHRemoteCapabilitySessionSummary(
            protocolCategory: .version1,
            helperVersionCategory: .bundledCompatible,
            capabilities: [.control, .filesystemTransport, .remoteToolIngress]
          )
        )
      )
    )
    let binding = try #require(registry.sshRemoteCWDBindings[paneID])
    registry.sshRemoteCapabilityGenerations[paneID] = capabilityGeneration
    registry.sshRemoteCapabilitySnapshots[paneID] = capability
    let cwdSnapshot = try #require(
      SSHRemoteCWDReducer.reduce(
        nil,
        event: SSHRemoteCWDReducerEvent(
          authentication: .authenticated,
          report: SSHRemoteCWDReportInput(
            reporterInstanceID: reporterSentinel,
            reportSequence: 0,
            shell: .zsh,
            path: pathSentinel
          ),
          paneContentID: paneID,
          processGeneration: binding.processGeneration,
          capabilityConnectionGeneration: capabilityGeneration,
          remoteCapabilitySessionID: sessionSentinel,
          launchIdentity: launchIdentity
        )
      ).state?.snapshot
    )
    registry.applySSHRemoteCWDSnapshot(
      SSHRemoteCWDStoreTransition(
        revision: 1,
        paneContentID: paneID,
        processGeneration: binding.processGeneration,
        capabilityGeneration: capabilityGeneration,
        remoteCapabilitySessionID: sessionSentinel,
        channel: channel,
        launchIdentity: launchIdentity,
        snapshot: cwdSnapshot,
        diagnostic: .accepted
      ),
      paneContentID: paneID,
      binding: binding,
      generation: capabilityGeneration
    )
    let renderedConfiguration = try #require(adapter.debugRenderedConfiguration(for: paneID))
    let debugSnapshot = try #require(adapter.debugSnapshot(for: paneID))
    let registryDebugSnapshot = try #require(registry.debugSnapshot(for: paneID))
    let publicArtifacts = [
      String(describing: launch),
      String(reflecting: launch),
      renderedConfiguration,
      String(describing: debugSnapshot),
      String(reflecting: debugSnapshot),
      String(describing: registryDebugSnapshot),
      String(reflecting: registryDebugSnapshot),
      String(describing: launch.environment),
    ].joined(separator: "|")

    #expect(launch.environment == ["VISIBLE_CALLER_VALUE": "visible"])
    #expect(encodedChannel != "stale-caller-channel-recorded")
    #expect(!publicArtifacts.contains(encodedChannel))
    #expect(!publicArtifacts.contains("stale-caller-channel-recorded"))
    #expect(!publicArtifacts.contains(SSHRemoteCWDChannel.environmentName))
    for sentinel in [
      pathSentinel,
      sessionSentinel,
      reporterSentinel.rawValue,
      profileID.uuidString,
      profile.address,
      profile.username!,
    ] {
      #expect(!publicArtifacts.contains(sentinel))
    }
    #expect(!renderedConfiguration.contains(encodedChannel))
    #expect(!renderedConfiguration.contains(SSHRemoteCWDChannel.environmentName))
    #expect(!debugSnapshot.environmentKeys.contains(SSHRemoteCWDChannel.environmentName))
    #expect(registryDebugSnapshot.paneContentID == paneID)
    #expect(registryDebugSnapshot.state == .running)
    #expect(registryDebugSnapshot.environmentKeys == ["VISIBLE_CALLER_VALUE"])
    #expect(renderedConfiguration.contains("env = VISIBLE_CALLER_VALUE=visible"))
  }

  @Test func testGhosttySPMAdapterRetainsRequestedLaunchContext() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty")

    let result = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 2,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "CUSTOM_FLAG": "1",
          "IBUDO_PANE_ID": paneID.rawValue,
          "SHELL": "/bin/bash",
        ],
        profileID: "default"
      )
    )

    #expect(result == .prepared(paneID, state: .pendingSurface))
    XCTAssertEqual(
      adapter.hostView(for: paneID).accessibilityIdentifier(),
      "ibudo-ghostty-terminal-pane-ghostty"
    )
    #expect(adapter.debugSnapshot(for: paneID)?.requestedCWD == "/tmp/ghostty-cwd")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["CUSTOM_FLAG", "IBUDO_PANE_ID", "SHELL"]
    )
  }

  @Test func testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig() {
    let rendered = GhosttyLaunchEnvironment.renderedConfiguration(
      for: [
        "IBUDO_PANE_ID": "pane-1",
        "CUSTOM_FLAG": "1",
      ]
    )

    XCTAssertEqual(
      rendered,
      "env = CUSTOM_FLAG=1\nenv = IBUDO_PANE_ID=pane-1"
    )
  }

  @Test func testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig() {
    let nul = String(UnicodeScalar(0)!)

    let environment = [
      "GOOD": "ok",
      "EQUALS_IN_VALUE": "a=b",
      "": "empty-key",
      "BAD=KEY": "bad-key",
      "NUL\(nul)KEY": "bad-key",
      "EMPTY_VALUE": "",
      "NUL_VALUE": "a\(nul)b",
      "NEWLINE_VALUE": "a\nb",
      "RETURN_VALUE": "a\rb",
    ]

    XCTAssertEqual(
      GhosttyLaunchEnvironment.sanitized(environment),
      [
        "EMPTY_VALUE": "",
        "GOOD": "ok",
        "EQUALS_IN_VALUE": "a=b",
      ]
    )
    XCTAssertEqual(
      GhosttyLaunchEnvironment.renderedConfiguration(for: environment),
      "env = EMPTY_VALUE=\nenv = EQUALS_IN_VALUE=a=b\nenv = GOOD=ok"
    )
  }

  @Test func testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty")
    let nul = String(UnicodeScalar(0)!)
    let environment = [
      "GOOD": "ok",
      "EQUALS_IN_VALUE": "a=b",
      "": "empty-key",
      "BAD=KEY": "bad-key",
      "NUL\(nul)KEY": "bad-key",
      "EMPTY_VALUE": "",
      "NUL_VALUE": "a\(nul)b",
      "NEWLINE_VALUE": "a\nb",
      "RETURN_VALUE": "a\rb",
      "SHELL": "/bin/bash",
    ]

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: environment
      )
    )

    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      [
        "EMPTY_VALUE",
        "EQUALS_IN_VALUE",
        "GOOD",
        "SHELL",
      ]
    )
  }

  @Test func testGhosttySPMAdapterStoresLaunchEnvironmentInRenderedGhosttyConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "CUSTOM_FLAG": "1",
          "EMPTY_VALUE": "",
          "SHELL": "/bin/bash",
        ]
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)

    #expect(renderedConfig != nil)
    #expect(renderedConfig?.contains("env = CUSTOM_FLAG=1") == true)
    #expect(renderedConfig?.contains("env = EMPTY_VALUE=") == true)
    #expect(renderedConfig?.contains("env = SHELL=/bin/bash") == true)
    #expect(renderedConfig?.contains("TerminalLaunchEnvironmentScope") != true)
  }

  @Test func testGhosttySPMAdapterUsesEffectiveTerminalConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["IBUDO_PANE_ID": "pane-config"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nbackground-opacity = 0\n",
          fingerprint: "config-17",
          layerNames: ["ibudo_toml", "runtime_overrides"]
        )
      )
    )

    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "config-17")
  }

  @Test func testGhosttySPMAdapterDoesNotAppendDefaultThemeOverGeneratedConfig() throws {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-theme")
    // An absolute theme path keeps the test independent of themes installed on the machine.
    let theme = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-theme-\(UUID().uuidString)")
    try Data("palette = 0=#1d2021\n".utf8).write(to: theme)
    defer { try? FileManager.default.removeItem(at: theme) }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "theme = \(theme.path)\n",
          fingerprint: "theme-file",
          layerNames: ["imported_ghostty"]
        )
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    #expect(renderedConfig?.contains("theme = \(theme.path)") == true)
    #expect(renderedConfig?.contains("background = 212121") != true)
    #expect(renderedConfig?.contains("foreground = D0D0D0") != true)
    #expect(renderedConfig?.contains("background = F7F7F7") != true)
    #expect(renderedConfig?.contains("foreground = 000000") != true)
  }

  @Test func testGhosttySPMAdapterUsesSandwichSlicesAsExecutableConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-sandwich")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nbackground-opacity = 0\nbackground-blur = 0\n",
          fingerprint: "sandwich-config",
          layerNames: ["ibudo_defaults", "runtime_overrides"],
          preRecursiveContents: "font-size = 17\n",
          postRecursiveContents: "background-opacity = 0\nbackground-blur = 0\n"
        )
      )
    )

    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "sandwich-config")
    #expect(adapter.debugSnapshot(for: paneID)?.configDiagnostics == [])
    #expect(adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("background-opacity = 0") == true)
  }

  @Test func testGhosttySPMAdapterAddsShellIntegrationEnvironmentToEffectiveConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )
    let paneID = PaneContentID("pane-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\n",
          fingerprint: "config-17",
          layerNames: ["ibudo_toml"]
        )
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    XCTAssertTrue(
      renderedConfig?.contains(
        "env = GHOSTTY_RESOURCES_DIR=/Applications/Ibudo.app/Contents/Resources") == true
    )
    XCTAssertTrue(
      renderedConfig?.contains(
        "env = ZDOTDIR=/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh")
        == true
    )
  }

  @Test func testGhosttySPMAdapterReportsInjectedShellIntegrationDuringPrepare() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )
    let paneID = PaneContentID("pane-shell-injected")
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"]
      )
    )

    #expect(signals == [.shellIntegrationStatus(.injected)])
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["GHOSTTY_RESOURCES_DIR", "SHELL", "ZDOTDIR"]
    )
  }

  @Test func testGhosttySPMAdapterReportsUnavailableShellIntegrationWhenBootstrapIsMissing() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { _ in false }
    )
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-shell-unavailable",
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"]
      )
    )

    #expect(signals == [.shellIntegrationStatus(.unavailable)])
  }

  @Test func testGhosttySPMAdapterReportsDisabledShellIntegrationAndDoesNotInjectEnvironment() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )
    let paneID = PaneContentID("pane-shell-disabled")
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "font-size = 17\nshell-integration = none\n",
          fingerprint: "shell-disabled",
          layerNames: ["ibudo_toml"]
        )
      )
    )

    #expect(signals == [.shellIntegrationStatus(.disabled)])
    #expect(adapter.debugSnapshot(for: paneID)?.environmentKeys == ["SHELL"])
    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    #expect(renderedConfig?.contains("env = GHOSTTY_RESOURCES_DIR=") != true)
    #expect(renderedConfig?.contains("env = ZDOTDIR=") != true)
  }

  @Test func testImportedGhosttyConfigDisablesLocalAndPublishedShellIntegration() throws {
    let root = FileManager.default.temporaryDirectory
    let name = "ibudo-shell-integration-\(UUID().uuidString)"
    let imported = root.appendingPathComponent("\(name).conf")
    let shellConfig = root.appendingPathComponent("\(name)-shell.conf")
    defer {
      try? FileManager.default.removeItem(at: imported)
      try? FileManager.default.removeItem(at: shellConfig)
    }
    try "config-file = ?\(name)-missing.conf\nconfig-file = \(shellConfig.lastPathComponent)\n"
      .write(to: imported, atomically: true, encoding: .utf8)
    try "shell-integration = none\n".write(to: shellConfig, atomically: true, encoding: .utf8)
    let configuration = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: imported.path,
        shouldReadImportedGhosttyConfig: true
      ))
    try expectLocalAndPublishedShellIntegrationDisabled(for: configuration)
  }

  // Run with XDG_CONFIG_HOME pointing at an empty directory: a machine with its own
  // ~/.config/ghostty/themes/Dracula is searched first and would hide a missing built-in theme.
  @Test func testImportedGhosttyConfigWithBuiltInThemeIsAccepted() throws {
    let imported = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-built-in-theme-\(UUID().uuidString).conf")
    defer { try? FileManager.default.removeItem(at: imported) }
    try "theme = Dracula\nfont-size = 23\n".write(to: imported, atomically: true, encoding: .utf8)
    let configuration = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: imported.path,
        shouldReadImportedGhosttyConfig: true
      ))
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-built-in-theme")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )

    let snapshot = try #require(adapter.debugSnapshot(for: paneID))
    #expect(snapshot.configDiagnostics.isEmpty)
    #expect(snapshot.configFingerprint == configuration.fingerprint)
    // The imported file carries font-size = 23; its config-file layer must survive the launch.
    #expect(adapter.debugRenderedConfiguration(for: paneID)?.contains(imported.path) == true)
  }

  @Test func testRejectedGeneratedConfigPreservesExplicitShellIntegrationOptOut() throws {
    let imported = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-invalid-shell-integration-\(UUID().uuidString).conf")
    defer { try? FileManager.default.removeItem(at: imported) }
    try "font-size = 19\n".write(to: imported, atomically: true, encoding: .utf8)
    let configuration = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: imported.path,
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: [.custom("not-a-real-ghostty-option", "true"), .shellIntegration(false)]
      ))
    try expectLocalAndPublishedShellIntegrationDisabled(for: configuration)
  }

  private func expectLocalAndPublishedShellIntegrationDisabled(
    for configuration: EffectiveTerminalConfiguration
  ) throws {
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .local(LocalServerService(socketPath: unreachableLocalServerSocketPath)),
      makeServerStatusView: { _, _, _ in NSView() },
      shellIntegrationResourcesURL: URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources"),
      shellIntegrationProcessEnvironment: [:],
      shellIntegrationFileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )
    var signals: [TerminalMetadataSignal] = []
    adapter.metadataHandler = { _, signal in
      signals.append(signal)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: "pane-shell-import",
        paneIndex: 1,
        requestedCWD: "/tmp",
        environment: ["SHELL": "/bin/zsh"],
        effectiveConfiguration: configuration
      )
    )

    #expect(signals == [.shellIntegrationStatus(.disabled)])
    #expect(adapter.debugSnapshot(for: "pane-shell-import")?.environmentKeys == ["SHELL"])

    #if GHOSTTY_HOST_CONFIGURATION
    let policy = try #require(GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
      for: configuration,
      whenLastPaneExits: .default
    ))
    let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any]
    #expect(payload?["shellIntegration"] as? Bool == false)
    #endif
  }

  #if GHOSTTY_HOST_CONFIGURATION
  @Test func testOwnerPolicyPublishesConfiguredScrollbackLimits() throws {
    let configuration = EffectiveTerminalConfiguration(
      contents: "scrollback-limit = 123456\nscrollback-limit-lines = 2000\n",
      fingerprint: "scrollback-policy",
      layerNames: ["ibudo_toml"])
    let policy = try #require(GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
      for: configuration, whenLastPaneExits: .default))
    let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any]
    #expect(payload?["scrollbackLimit"] as? UInt == 123_456)
    #expect(payload?["scrollbackLimitLines"] as? UInt == 2_000)
  }

  @Test func testOwnerPolicyPublishesNewItemPositions() throws {
    let configuration = EffectiveTerminalConfiguration(
      contents: "", fingerprint: "positions-policy", layerNames: ["ibudo_toml"])
    let defaults = try #require(GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
      for: configuration, whenLastPaneExits: .default))
    let defaultPayload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any]
    #expect(defaultPayload?["newPanePosition"] as? String == "end")
    #expect(defaultPayload?["newTabPosition"] as? String == "end")

    let policy = try #require(GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
      for: configuration, whenLastPaneExits: .default,
      newPanePosition: .afterCurrent, newTabPosition: .afterCurrent))
    let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any]
    #expect(payload?["newPanePosition"] as? String == "after_current")
    #expect(payload?["newTabPosition"] as? String == "after_current")
  }

  @Test func testOwnerPolicyPublishesResolvedAppearance() throws {
    let configuration = EffectiveTerminalConfiguration(
      contents: "background = #102030\npalette = 1=#123456\ncursor-style = bar\n",
      fingerprint: "appearance-policy",
      layerNames: ["ibudo_toml"])
    let policy = try #require(GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
      for: configuration, whenLastPaneExits: .default))
    let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any]
    let appearance = try #require(payload?["appearance"] as? [String: Any])
    let colors = appearance["colors"] as? [String: String]
    let palette = appearance["palette"] as? [String: String]
    #expect(colors?["background"] == "#102030")
    #expect(palette?["1"] == "#123456")
    #expect(appearance["cursorStyle"] as? String == "bar")
  }
  #endif

  @Test func testGhosttySPMAdapterDoesNotStoreRejectedGeneratedConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-invalid-config")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "not-a-real-ghostty-option = true\n",
          fingerprint: "bad-config",
          layerNames: ["ibudo_toml"]
        )
      )
    )

    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint != "bad-config")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.configDiagnostics.map(\.diagnosticCode),
      ["terminal_config_runtime_rejected"]
    )
  }

  @Test func testGhosttySPMAdapterAppliesExplicitReloadForMatchingFingerprint() {
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-config")
    let configuration = EffectiveTerminalConfiguration(
      contents: "font-size = 17\n",
      fingerprint: "config-17",
      layerNames: ["ibudo_toml"]
    )

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )

    let result = adapter.reloadConfiguration(configuration, for: paneID, source: .explicitAction)

    #expect(result == .applied(paneID, fingerprint: "config-17"))
    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == "config-17")
  }

  @Test func testGhosttyShellIntegrationEnvironmentRedirectsZshStartup() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: ["SHELL": "/bin/zsh"],
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: {
        $0 == "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh/.zshenv"
      }
    )

    XCTAssertEqual(
      environment["GHOSTTY_RESOURCES_DIR"],
      "/Applications/Ibudo.app/Contents/Resources"
    )
    XCTAssertEqual(
      environment["ZDOTDIR"],
      "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh"
    )
    #expect(environment["GHOSTTY_ZSH_ZDOTDIR"] == nil)
  }

  @Test func testGhosttyShellIntegrationEnvironmentPreservesExistingZdotdir() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: ["SHELL": "/bin/zsh", "ZDOTDIR": "/Users/asyl/.config/zsh"],
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    #expect(environment["GHOSTTY_ZSH_ZDOTDIR"] == "/Users/asyl/.config/zsh")
    XCTAssertEqual(
      environment["ZDOTDIR"],
      "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh"
    )
  }

  @Test func testGhosttyShellIntegrationEnvironmentLeavesNonZshShellsUntouched() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/bash", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    #expect(environment == base)
  }

  @Test func testGhosttyShellIntegrationEnvironmentLeavesEnvironmentWhenBootstrapIsMissing() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/zsh", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { _ in false }
    )

    #expect(environment == base)
  }

}
