import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension GhosttyTerminalRuntimeSPMTests {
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

}
