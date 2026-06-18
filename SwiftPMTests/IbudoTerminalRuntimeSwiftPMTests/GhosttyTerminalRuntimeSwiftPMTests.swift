import AppKit
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyTerminalRuntimeSPMTests {
   @Test func testGhosttySPMAdapterRetainsRequestedLaunchContext() {
    let adapter = GhosttyTerminalRuntimeAdapter()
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
    let adapter = GhosttyTerminalRuntimeAdapter()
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
    let adapter = GhosttyTerminalRuntimeAdapter()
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
    let adapter = GhosttyTerminalRuntimeAdapter()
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

   @Test func testGhosttySPMAdapterDoesNotAppendDefaultThemeOverGeneratedConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-theme")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: "theme = gruvbox\n",
          fingerprint: "theme-gruvbox",
          layerNames: ["imported_ghostty"]
        )
      )
    )

    let renderedConfig = adapter.debugRenderedConfiguration(for: paneID)
    #expect(renderedConfig?.contains("theme = gruvbox") == true)
    #expect(renderedConfig?.contains("background = 212121") != true)
    #expect(renderedConfig?.contains("foreground = D0D0D0") != true)
    #expect(renderedConfig?.contains("background = F7F7F7") != true)
    #expect(renderedConfig?.contains("foreground = 000000") != true)
  }

   @Test func testGhosttySPMAdapterUsesSandwichSlicesAsExecutableConfig() {
    let adapter = GhosttyTerminalRuntimeAdapter()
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

   @Test func testGhosttySPMAdapterDoesNotFollowImportedConfigForShellIntegrationStatus() {
    let adapter = GhosttyTerminalRuntimeAdapter(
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
        effectiveConfiguration: EffectiveTerminalConfiguration(
          contents: #"config-file = "/Users/example/.config/ghostty/config""#,
          fingerprint: "import-only",
          layerNames: ["imported_ghostty"],
          preRecursiveContents: #"config-file = "/Users/example/.config/ghostty/config""#,
          postRecursiveContents: ""
        )
      )
    )

    #expect(signals == [.shellIntegrationStatus(.injected)])
  }

   @Test func testGhosttySPMAdapterDoesNotStoreRejectedInitialEffectiveConfiguration() {
    let adapter = GhosttyTerminalRuntimeAdapter()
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
          layerNames: ["imported_ghostty"]
        )
      )
    )

    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint != "bad-config")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.configDiagnostics.map(\.diagnosticCode),
      ["terminal_config_import_invalid"]
    )
  }

   @Test func testGhosttySPMAdapterReportsReloadUnchangedForMatchingFingerprint() {
    let adapter = GhosttyTerminalRuntimeAdapter()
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

    #expect(result == .unchanged(paneID, fingerprint: "config-17"))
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

   @Test func testGhosttySurfaceReadinessRetriesBeforeFailing() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForWindow),
      .waitForWindow
    )
    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForSize),
      .waitForSize
    )
    #expect(readiness.surfaceCreationAttemptCount == 0)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 2)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .fail(.terminalSurfaceCreationFailed)
    )
    #expect(readiness.surfaceCreationAttemptCount == 3)
  }

   @Test func testGhosttySurfaceReadinessStoresLatestRenderableResize() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 0, height: 200), scale: 2),
      .waitForSize
    )
    #expect(readiness.pendingResize == nil)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 400, height: 300), scale: 2),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 400, height: 300), scale: 2)
    )

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 640, height: 480), scale: 1),
      .scheduleDeferredResize
    )
    XCTAssertEqual(
      readiness.pendingResize,
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

   @Test func testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    #expect(readiness.surfaceCreationAttemptCount == 1)

    readiness.recordSurfaceAttached()

    #expect(readiness.surfaceCreationAttemptCount == 0)
    #expect(readiness.pendingResize == nil)
  }

   @Test func testGhosttySPMAdapterRequiresConfirmationWhenGhosttyPredicateRequiresIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(closeConfirmationPredicate: { paneID, _ in
      predicateRequests.append(paneID)
      return true
    })
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    switch adapter.close(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      #expect(prompt.id == "terminal-close-pane-ghostty")
      #expect(prompt.title == "Close Terminal?")
    default:
      Issue.record("Expected close confirmation for running Ghostty terminal")
    }
    #expect(adapter.debugSnapshot(for: paneID)?.state == .running)
    #expect(predicateRequests == [paneID])

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    #expect(predicateRequests == [paneID, paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

   @Test func testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt() {
    var predicateRequests: [PaneContentID] = []
    let adapter = GhosttyTerminalRuntimeAdapter(
      closeConfirmationPredicate: { paneContentID, _ in
        predicateRequests.append(paneContentID)
        return false
      }
    )
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(adapter.close(paneID, reason: .userRequested) == .closed(paneID))
    #expect(predicateRequests == [paneID])
    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
  }

   @Test func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    var lifecycleEvents: [(PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?)] = []
    adapter.lifecycleHandler = { paneContentID, state, failureCode in
      lifecycleEvents.append((paneContentID, state, failureCode))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )

    #expect(adapter.debugSnapshot(for: paneID)?.state == .failed)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == .terminalSurfaceCreationFailed)
    #expect(lifecycleEvents.count == 1)
    #expect(lifecycleEvents.first?.0 == paneID)
    #expect(lifecycleEvents.first?.1 == .failed)
    #expect(lifecycleEvents.first?.2 == .terminalSurfaceCreationFailed)
  }

   @Test func testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    let liveHost = adapter.hostView(for: paneID)
    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )
    let failedHost = adapter.hostView(for: paneID)

    #expect(failedHost !== liveHost)
    XCTAssertEqual(
      failedHost.accessibilityIdentifier(),
      "ibudo-ghostty-terminal-failed-pane-ghostty"
    )
    #expect((failedHost as? NSTextField)?.stringValue == "Terminal failed to start")
  }

   @Test func testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.resize(paneID, to: CGSize(width: 320, height: 200), scale: 2)
    adapter.resize(paneID, to: CGSize(width: 640, height: 480), scale: 1)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .pendingSurface)
    #expect(adapter.debugSnapshot(for: paneID)?.failureCode == nil)
    XCTAssertEqual(
      adapter.debugPendingSurfaceResize(for: paneID),
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

   @Test func testGhosttySPMAdapterReportsUnknownExitAfterAliveCloseCallback() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports == [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

   @Test func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.map(\.0) == [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

   @Test func testGhosttySPMAdapterUsesChildExitMetadataReceivedAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    #expect(reports.count == 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(
      reports,
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

   @Test func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    #expect(reports.count == 1)
    #expect(reports.first == .unknown(source: .ghosttyCloseWithoutExitMetadata))
  }

  @Test func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)

    #expect(adapter.debugSnapshot(for: paneID)?.state == .closing)
    #expect(reports == [])
  }

   @Test func testGhosttyDelegateRoutesMetadataSignalsThroughAdapter() throws {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-metadata")
    var signals: [(PaneContentID, TerminalMetadataSignal)] = []
    adapter.metadataHandler = { paneContentID, signal in
      signals.append((paneContentID, signal))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: ["SHELL": "/bin/bash"]
      )
    )

    let terminalView = try #require(adapter.hostView(for: paneID) as? TerminalView)
    let titleDelegate = try #require(terminalView.delegate as? any TerminalSurfaceTitleDelegate)
    let progressDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceProgressReportDelegate)
    let notificationDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceDesktopNotificationDelegate)
    let commandDelegate = try #require(
      terminalView.delegate as? any TerminalSurfaceCommandFinishedDelegate)
    signals.removeAll()

    titleDelegate.terminalDidChangeTitle("zsh")
    progressDelegate.terminalDidReportProgress(state: .set, percent: 42)
    notificationDelegate.terminalDidRequestDesktopNotification(title: "Build", body: "Done")
    commandDelegate.terminalDidFinishCommand(exitCode: 0, durationNanos: 99)

    XCTAssertEqual(
      signals.map(\.0),
      [paneID, paneID, paneID, paneID]
    )
    XCTAssertEqual(
      signals.map(\.1),
      [
        .title("zsh"),
        .progress(TerminalProgressMetadata(state: .set, percent: 42)),
        .desktopNotification(TerminalDesktopNotificationReport(title: "Build", body: "Done")),
        .commandFinished(TerminalCommandFinishedReport(exitCode: 0, durationNanos: 99)),
      ]
    )
  }
}
