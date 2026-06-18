import AppKit
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class GhosttyTerminalRuntimeSPMTests: XCTestCase {
  func testGhosttySPMAdapterRetainsRequestedLaunchContext() {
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

    XCTAssertEqual(result, .prepared(paneID, state: .pendingSurface))
    XCTAssertEqual(
      adapter.hostView(for: paneID).accessibilityIdentifier(),
      "ibudo-ghostty-terminal-pane-ghostty"
    )
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.requestedCWD, "/tmp/ghostty-cwd")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["CUSTOM_FLAG", "IBUDO_PANE_ID", "SHELL"]
    )
  }

  func testGhosttyLaunchEnvironmentRendersDeterministicGhosttyEnvConfig() {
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

  func testGhosttyLaunchEnvironmentDropsEntriesThatCannotBeRenderedAsGhosttyEnvConfig() {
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

  func testGhosttySPMAdapterStoresSanitizedLaunchEnvironmentInSnapshot() {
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

  func testGhosttySPMAdapterStoresLaunchEnvironmentInRenderedGhosttyConfig() {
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

    XCTAssertNotNil(renderedConfig)
    XCTAssertTrue(renderedConfig?.contains("env = CUSTOM_FLAG=1") == true)
    XCTAssertTrue(renderedConfig?.contains("env = EMPTY_VALUE=") == true)
    XCTAssertTrue(renderedConfig?.contains("env = SHELL=/bin/bash") == true)
    XCTAssertFalse(renderedConfig?.contains("TerminalLaunchEnvironmentScope") == true)
  }

  func testGhosttySPMAdapterUsesEffectiveTerminalConfiguration() {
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
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.configFingerprint, "config-17")
  }

  func testGhosttySPMAdapterDoesNotAppendDefaultThemeOverGeneratedConfig() {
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
    XCTAssertTrue(renderedConfig?.contains("theme = gruvbox") == true)
    XCTAssertFalse(renderedConfig?.contains("background = 212121") == true)
    XCTAssertFalse(renderedConfig?.contains("foreground = D0D0D0") == true)
    XCTAssertFalse(renderedConfig?.contains("background = F7F7F7") == true)
    XCTAssertFalse(renderedConfig?.contains("foreground = 000000") == true)
  }

  func testGhosttySPMAdapterUsesSandwichSlicesAsExecutableConfig() {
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

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.configFingerprint, "sandwich-config")
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.configDiagnostics, [])
    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("font-size = 17") == true)
    XCTAssertTrue(
      adapter.debugRenderedConfiguration(for: paneID)?.contains("background-opacity = 0") == true)
  }

  func testGhosttySPMAdapterAddsShellIntegrationEnvironmentToEffectiveConfiguration() {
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

  func testGhosttySPMAdapterDoesNotStoreRejectedInitialEffectiveConfiguration() {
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

    XCTAssertNotEqual(adapter.debugSnapshot(for: paneID)?.configFingerprint, "bad-config")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.configDiagnostics.map(\.diagnosticCode),
      ["terminal_config_import_invalid"]
    )
  }

  func testGhosttySPMAdapterReportsReloadUnchangedForMatchingFingerprint() {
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

    XCTAssertEqual(result, .unchanged(paneID, fingerprint: "config-17"))
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.configFingerprint, "config-17")
  }

  func testGhosttyShellIntegrationEnvironmentRedirectsZshStartup() {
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
    XCTAssertNil(environment["GHOSTTY_ZSH_ZDOTDIR"])
  }

  func testGhosttyShellIntegrationEnvironmentPreservesExistingZdotdir() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: ["SHELL": "/bin/zsh", "ZDOTDIR": "/Users/asyl/.config/zsh"],
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    XCTAssertEqual(environment["GHOSTTY_ZSH_ZDOTDIR"], "/Users/asyl/.config/zsh")
    XCTAssertEqual(
      environment["ZDOTDIR"],
      "/Applications/Ibudo.app/Contents/Resources/shell-integration/zsh"
    )
  }

  func testGhosttyShellIntegrationEnvironmentLeavesNonZshShellsUntouched() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/bash", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { $0.hasSuffix("/shell-integration/zsh/.zshenv") }
    )

    XCTAssertEqual(environment, base)
  }

  func testGhosttyShellIntegrationEnvironmentLeavesEnvironmentWhenBootstrapIsMissing() {
    let resourcesURL = URL(fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources")
    let base = ["SHELL": "/bin/zsh", "CUSTOM_FLAG": "1"]

    let environment = GhosttyTerminalRuntimeAdapter.environmentWithGhosttyShellIntegration(
      base: base,
      resourcesURL: resourcesURL,
      processEnvironment: [:],
      fileExists: { _ in false }
    )

    XCTAssertEqual(environment, base)
  }

  func testGhosttySurfaceReadinessRetriesBeforeFailing() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForWindow),
      .waitForWindow
    )
    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .waitingForSize),
      .waitForSize
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 0)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 1)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 2)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .fail(.terminalSurfaceCreationFailed)
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 3)
  }

  func testGhosttySurfaceReadinessStoresLatestRenderableResize() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordResize(size: CGSize(width: 0, height: 200), scale: 2),
      .waitForSize
    )
    XCTAssertNil(readiness.pendingResize)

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

  func testGhosttySurfaceReadinessResetsRetryBudgetAfterAttach() {
    var readiness = GhosttySurfaceReadinessState(maxSurfaceCreationAttempts: 3)

    XCTAssertEqual(
      readiness.recordSurfaceCreationAttemptFinished(readiness: .ready),
      .scheduleSurfaceRetry
    )
    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 1)

    readiness.recordSurfaceAttached()

    XCTAssertEqual(readiness.surfaceCreationAttemptCount, 0)
    XCTAssertNil(readiness.pendingResize)
  }

  func testGhosttySPMAdapterRequiresConfirmationWhenGhosttyPredicateRequiresIt() {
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
      XCTAssertEqual(prompt.id, "terminal-close-pane-ghostty")
      XCTAssertEqual(prompt.title, "Close Terminal?")
    default:
      XCTFail("Expected close confirmation for running Ghostty terminal")
    }
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .running)
    XCTAssertEqual(predicateRequests, [paneID])

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    XCTAssertEqual(predicateRequests, [paneID, paneID])
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  }

  func testGhosttySPMAdapterClosesRunningShellWithoutConfirmationWhenGhosttyPredicateAllowsIt() {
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

    XCTAssertEqual(adapter.close(paneID, reason: .userRequested), .closed(paneID))
    XCTAssertEqual(predicateRequests, [paneID])
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  }

  func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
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

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .failed)
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.failureCode, .terminalSurfaceCreationFailed)
    XCTAssertEqual(lifecycleEvents.count, 1)
    XCTAssertEqual(lifecycleEvents.first?.0, paneID)
    XCTAssertEqual(lifecycleEvents.first?.1, .failed)
    XCTAssertEqual(lifecycleEvents.first?.2, .terminalSurfaceCreationFailed)
  }

  func testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure() {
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

    XCTAssertNotIdentical(failedHost, liveHost)
    XCTAssertEqual(
      failedHost.accessibilityIdentifier(),
      "ibudo-ghostty-terminal-failed-pane-ghostty"
    )
    XCTAssertEqual((failedHost as? NSTextField)?.stringValue, "Terminal failed to start")
  }

  func testGhosttySPMAdapterStoresLatestPendingResizeWithoutFailingSurface() {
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

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .pendingSurface)
    XCTAssertNil(adapter.debugSnapshot(for: paneID)?.failureCode)
    XCTAssertEqual(
      adapter.debugPendingSurfaceResize(for: paneID),
      GhosttyPendingSurfaceResize(size: CGSize(width: 640, height: 480), scale: 1)
    )
  }

  func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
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

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
    XCTAssertEqual(reports.map(\.0), [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

  func testGhosttySPMAdapterReportsUnknownExitAfterConfirmedClose() {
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

    XCTAssertEqual(reports, [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  func testGhosttySPMAdapterReportsUnknownExitAfterAliveCloseCallback() {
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

    XCTAssertEqual(reports, [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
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

    XCTAssertEqual(reports.count, 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(reports.map(\.0), [paneID])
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

  func testGhosttySPMAdapterUsesChildExitMetadataReceivedAfterConfirmedClose() {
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

    XCTAssertEqual(reports.count, 0)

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

  func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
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

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first, .unknown(source: .ghosttyCloseWithoutExitMetadata))
  }

  func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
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

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
    XCTAssertEqual(reports, [])
  }
}
