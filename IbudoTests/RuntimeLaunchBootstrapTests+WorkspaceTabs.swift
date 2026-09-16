import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.workspaceTabStore.actionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabCreateClaimsNewTerminalKeyboardOwner() throws {
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, "pane-2")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let attributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-2")
  }

  func testWorkspaceTabCreateFromNativeInputContextClaimsNewTerminalKeyboardOwner() throws {
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    var nativeInputContext = runtime.currentActionContext(focusedWindowID: "window-1")
    nativeInputContext.keyboardOwnerPane = nil

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: nativeInputContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, "pane-2")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let attributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-2")
  }

  func testCoordinatorPaneFocusAttemptsTerminalFocusOnce() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let focusCountBefore = adapter.focusedPaneContentIDs.count

    let result = runtime.focusTransitionCoordinator.focusPane(
      "pane-1",
      context: context,
      reason: .paneFocusAction
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(Array(adapter.focusedPaneContentIDs.dropFirst(focusCountBefore)), ["pane-1"])

    XCTAssertEqual(
      Array(adapter.focusedPaneContentIDs.dropFirst(focusCountBefore)),
      ["pane-1"]
    )
  }

  func testCoordinatorKeyboardOwnerStaysPendingWhenBonsplitSurfaceIsCreatedLater() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let placeholder = runtime.workspaceTabStore.reservePlaceholderPaneIdentity()
    _ = runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    _ = runtime.workspaceTabStore.focusPaneContent("pane-2", in: "tab-1")
    let context = try XCTUnwrap(runtime.actionContext(tabID: "tab-1"))

    let result = runtime.focusTransitionCoordinator.focusPane(
      "pane-2",
      context: context,
      reason: .commandPaletteClosed
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertNil(runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: "tab-1"))

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneKeyboardOwner: runtime.paneKeyboardOwner(in:)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(surface.paneID(for: "pane-2"))
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }

  func testRuntimeWorkspaceAccessFollowsSelectedWorkspaceAndResolvesOwners() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    baseStore.showSidebarMode(PanelModeID.git, for: baseStore.selectedTabID)

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = runtime.selectedWorkspaceTabStore
    featureStore.showSidebarMode(PanelModeID.ports, for: featureStore.selectedTabID)

    XCTAssertTrue(runtime.workspaceTabStore === featureStore)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").workspaceTab?.id,
      "tab-2"
    )
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").activePanelMode,
      PanelModeID.ports
    )
    XCTAssertEqual(runtime.tabStore(containing: "tab-1")?.selectedTabID, "tab-1")
    XCTAssertTrue(runtime.tabStore(containing: "tab-1") === baseStore)

    let featurePaneID = try XCTUnwrap(featureStore.selectedTab?.paneContents.first?.id)
    let featureOwner = try XCTUnwrap(runtime.paneOwner(for: featurePaneID))
    XCTAssertEqual(featureOwner.workspaceID, "workspace-1")
    XCTAssertEqual(featureOwner.workspaceTabID, "tab-2")
    XCTAssertEqual(featureOwner.paneContentID, featurePaneID)
    XCTAssertTrue(featureOwner.tabStore === featureStore)

    _ = runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID)

    XCTAssertTrue(runtime.selectedWorkspaceTabStore === baseStore)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").workspaceTab?.id,
      "tab-1"
    )
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").activePanelMode,
      PanelModeID.git
    )
  }

  func testWorkspaceTabCreateMutatesSelectedWorkspaceOnly() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(hiddenStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(selectedStore.tabs.map(\.id), ["tab-2", "tab-3"])
    XCTAssertEqual(selectedStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabCloseTreatsHiddenWorkspaceTabIDAsNotFound() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = hiddenStore.createTab()
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-2")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
        ))
    )
    XCTAssertEqual(hiddenStore.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(selectedStore.tabs.map(\.id), ["tab-3"])
  }

  func testWorkspaceTabClosePreflightsEveryTerminalBeforeMutationThenTerminates() throws {
    let adapter = WorkspaceTabCloseOrderingTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    let secondPane = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first(where: { $0.id == "tab-1" })?.paneContents
        .first(where: { $0.id == "pane-2" })
    )
    runtime.terminalRuntimeBootstrap.prepare(secondPane, in: "tab-1")
    _ = runtime.workspaceTabStore.createTab()
    adapter.onPreflight = {
      XCTAssertTrue(runtime.workspaceTabStore.tabs.contains(where: { $0.id == "tab-1" }))
    }
    adapter.onTerminate = {
      XCTAssertFalse(runtime.workspaceTabStore.tabs.contains(where: { $0.id == "tab-1" }))
    }

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(adapter.preflightedPaneContentIDs, ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.terminatedPaneContentIDs, ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1", "pane-2"])
  }

  func testWorkspaceTabCloseCollectsEveryConfirmationBeforeMutation() async throws {
    let adapter = WorkspaceTabCloseOrderingTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let firstContext = runtime.currentActionContext(focusedWindowID: "window-1")
    let profileLaunchResult1 = try await runtime.actionDispatcher.dispatchAsync(
        SSHProfileActionFixture.request(address: "first"),
        context: firstContext
      )
    XCTAssertEqual(profileLaunchResult1, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let profileLaunchResult2 = try await runtime.actionDispatcher.dispatchAsync(
        SSHProfileActionFixture.request(address: "second"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(profileLaunchResult2, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let tabID = runtime.workspaceTabStore.selectedTabID
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPaneIDs = tab.paneContents.filter { $0.kind == .sshTerminal }.map(\.id)
    XCTAssertEqual(sshPaneIDs.count, 2)
    let firstPrompt = workspaceTabClosePrompt(for: sshPaneIDs[0])
    let secondPrompt = workspaceTabClosePrompt(for: sshPaneIDs[1])
    adapter.closePrompts = [sshPaneIDs[0]: firstPrompt, sshPaneIDs[1]: secondPrompt]
    _ = runtime.workspaceTabStore.createTab()
    let request = ActionRequest(
      id: "workspace_tab.close",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let tabIDsBefore = runtime.workspaceTabStore.tabs.map(\.id)
    let processStatesBefore = sshPaneIDs.map {
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: $0)?.state
    }

    let firstResult = runtime.actionDispatcher.dispatch(request, context: context)

    XCTAssertEqual(firstResult, .requiresConfirmation(firstPrompt))
    XCTAssertEqual(
      adapter.preflightedPaneContentIDs,
      tab.paneContents.filter { $0.kind.isTerminalLike }.map(\.id)
    )
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), tabIDsBefore)
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    let secondResult = runtime.actionDispatcher.dispatch(
      request,
      context: context,
      confirmation: .confirmed(firstPrompt.id)
    )

    XCTAssertEqual(secondResult, .requiresConfirmation(secondPrompt))
    XCTAssertEqual(Array(adapter.preflightedPaneContentIDs.suffix(2)), sshPaneIDs)
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), tabIDsBefore)
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    let invalidResult = runtime.actionDispatcher.dispatch(
      request,
      context: context,
      confirmation: .confirmed("invalid-workspace-tab-close")
    )

    XCTAssertEqual(invalidResult, .requiresConfirmation(secondPrompt))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), tabIDsBefore)
    XCTAssertEqual(
      sshPaneIDs.map { runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: $0)?.state },
      processStatesBefore
    )
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    adapter.onTerminatePane = { paneID in
      XCTAssertFalse(runtime.workspaceTabStore.tabs.contains(where: { $0.id == tabID }))
      if sshPaneIDs.contains(paneID) {
        XCTAssertEqual(
          runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: paneID)?.state,
          .cancelled
        )
      }
    }
    let finalResult = runtime.actionDispatcher.dispatch(
      request,
      context: context,
      confirmation: .confirmed(secondPrompt.id)
    )

    XCTAssertEqual(finalResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(Set(adapter.terminatedPaneContentIDs), Set(tab.paneContents.map(\.id)))
    XCTAssertEqual(Set(adapter.destroyedPaneContentIDs), Set(tab.paneContents.map(\.id)))
    XCTAssertEqual(
      sshPaneIDs.map { runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: $0)?.state },
      [.cancelled, .cancelled]
    )
  }

  func testWorkspaceTabCloseRepreflightsPaneWhenSSHStateChangesDuringConfirmation() async throws {
    let adapter = WorkspaceTabCloseOrderingTerminalAdapter()
    adapter.automaticallyReportsSSHExecSuccess = false
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let profileLaunchResult1 = try await runtime.actionDispatcher.dispatchAsync(
        SSHProfileActionFixture.request(address: "first"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(profileLaunchResult1, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    adapter.automaticallyReportsSSHExecSuccess = true
    let profileLaunchResult2 = try await runtime.actionDispatcher.dispatchAsync(
        SSHProfileActionFixture.request(address: "second"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )
    XCTAssertEqual(profileLaunchResult2, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let tabID = runtime.workspaceTabStore.selectedTabID
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPaneIDs = tab.paneContents.filter { $0.kind == .sshTerminal }.map(\.id)
    XCTAssertEqual(sshPaneIDs.count, 2)
    let firstPaneID = sshPaneIDs[0]
    let secondPaneID = sshPaneIDs[1]
    let firstPrompt = workspaceTabClosePrompt(for: firstPaneID)
    let secondPrompt = workspaceTabClosePrompt(for: secondPaneID)
    adapter.notRunningPaneIDs = [firstPaneID]
    adapter.closePrompts = [secondPaneID: secondPrompt]
    _ = runtime.workspaceTabStore.createTab()
    let request = ActionRequest(
      id: "workspace_tab.close",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let tabIDsBefore = runtime.workspaceTabStore.tabs.map(\.id)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: context),
      .requiresConfirmation(secondPrompt)
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: firstPaneID)?.state,
      .launching
    )
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    adapter.notRunningPaneIDs.remove(firstPaneID)
    adapter.closePrompts[firstPaneID] = firstPrompt
    adapter.reportSSHExecSucceeded(firstPaneID)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: context,
        confirmation: .confirmed(secondPrompt.id)
      ),
      .requiresConfirmation(firstPrompt)
    )
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), tabIDsBefore)
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: context,
        confirmation: .confirmed(firstPrompt.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
    XCTAssertEqual(Set(adapter.terminatedPaneContentIDs), Set(tab.paneContents.map(\.id)))
    XCTAssertEqual(Set(adapter.destroyedPaneContentIDs), Set(tab.paneContents.map(\.id)))
  }

  func testWorkspaceTabCloseRepreflightsSafeLocalPaneWhenClosePolicyChanges() throws {
    let adapter = WorkspaceTabCloseOrderingTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let surface = try XCTUnwrap(
      WorkspaceTabActionContextProjection(
        workspaceTabStore: runtime.workspaceTabStore,
        bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
      ).selectedBonsplitSurface()
    )
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    let tabID = runtime.workspaceTabStore.selectedTabID
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let paneIDs = tab.paneContents.filter { $0.kind.isTerminalLike }.map(\.id)
    XCTAssertEqual(paneIDs, ["pane-1", "pane-2"])
    runtime.terminalRuntimeBootstrap.prepare(tab.paneContents[1], in: tabID)
    let firstPrompt = workspaceTabClosePrompt(for: paneIDs[0])
    let secondPrompt = workspaceTabClosePrompt(for: paneIDs[1])
    adapter.closePrompts = [paneIDs[1]: secondPrompt]
    _ = runtime.workspaceTabStore.createTab()
    let request = ActionRequest(
      id: "workspace_tab.close",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let tabIDsBefore = runtime.workspaceTabStore.tabs.map(\.id)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: context),
      .requiresConfirmation(secondPrompt)
    )
    adapter.closePrompts[paneIDs[0]] = firstPrompt

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: context,
        confirmation: .confirmed(secondPrompt.id)
      ),
      .requiresConfirmation(firstPrompt)
    )
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), tabIDsBefore)
    XCTAssertEqual(adapter.terminatedPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: context,
        confirmation: .confirmed(firstPrompt.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
  }

  func testWorkspaceTabCloseRepreflightsUnchangedSafeLocalPaneOnRetry() throws {
    let adapter = WorkspaceTabCloseOrderingTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let surface = try XCTUnwrap(
      WorkspaceTabActionContextProjection(
        workspaceTabStore: runtime.workspaceTabStore,
        bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
      ).selectedBonsplitSurface()
    )
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    let tabID = runtime.workspaceTabStore.selectedTabID
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let paneIDs = tab.paneContents.filter { $0.kind.isTerminalLike }.map(\.id)
    runtime.terminalRuntimeBootstrap.prepare(tab.paneContents[1], in: tabID)
    let prompt = workspaceTabClosePrompt(for: paneIDs[1])
    adapter.closePrompts = [paneIDs[1]: prompt]
    _ = runtime.workspaceTabStore.createTab()
    let request = ActionRequest(
      id: "workspace_tab.close",
      payload: ["workspace_tab_id": .string(tabID.rawValue)]
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: context),
      .requiresConfirmation(prompt)
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: context,
        confirmation: .confirmed(prompt.id)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
    XCTAssertEqual(adapter.preflightedPaneContentIDs.filter { $0 == paneIDs[0] }.count, 2)
  }

  func testRuntimeSessionPersistenceWritesSelectedNonBaseWorkspaceSnapshot() throws {
    let lines = InMemoryTraceLineSink()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")

    runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base", "workspace-1"])
    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "storage.session.write"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_row_count"] as? Double, 2)
    XCTAssertEqual(attributes["selected_workspace_id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace_count"] as? Double, 2)
    XCTAssertEqual(attributes["workspace_tab_count"] as? Double, 2)
    XCTAssertEqual(attributes["pane_count"] as? Double, 2)
    XCTAssertEqual(attributes["layout_count"] as? Double, 2)
    XCTAssertEqual(attributes["warning_count"] as? Double, 0)
    XCTAssertFalse(lines.lines.contains { $0.contains("non_base_workspace_legacy_session_write") })
  }

  func testWorkspaceActionAvailabilityReflectsRuntimeState() throws {
    let bareDispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let missingRuntime = ActionUnavailable(
      reason: "Workspace runtime is not available for workspace.create.",
      diagnosticCode: "missing_workspace_runtime"
    )
    XCTAssertEqual(
      bareDispatcher.availability(
        ActionRequest(id: "workspace.create"), context: ActionContextSnapshot()),
      .unavailable(missingRuntime)
    )

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Only one workspace is available.",
          diagnosticCode: "single_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Only one workspace is available.",
          diagnosticCode: "single_workspace"
        ))
    )

    _ = runtime.createWorkspace(name: "Feature")
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext()
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext()
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("missing")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace was not found.",
          diagnosticCode: "workspace_not_found"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("base"), "name": .string("Base")]
        ),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "The default workspace cannot be changed.",
          diagnosticCode: "protected_default_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("base")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "The default workspace cannot be changed.",
          diagnosticCode: "protected_default_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("  ")]
        ),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace name cannot be empty.",
          diagnosticCode: "invalid_workspace_name"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
        context: runtime.currentActionContext()
      ),
      .available
    )
  }

}

@MainActor
private final class WorkspaceTabCloseOrderingTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClosePreflightingAdapter, TerminalChildTerminatingAdapter,
  SSHTerminalRuntimeAdapter, SSHProcessEvidenceReportingAdapter
{
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  private var handles = Set<PaneContentID>()
  private var hosts: [PaneContentID: NSView] = [:]
  private var sshGenerations: [PaneContentID: SSHProcessGeneration] = [:]
  private(set) var preflightedPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  var onPreflight: (() -> Void)?
  var onTerminate: (() -> Void)?
  var onTerminatePane: ((PaneContentID) -> Void)?
  var closePrompts: [PaneContentID: ActionConfirmationPrompt] = [:]
  var notRunningPaneIDs = Set<PaneContentID>()
  var automaticallyReportsSSHExecSuccess = true

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    sshGenerations[request.paneContentID] = request.generation
    if automaticallyReportsSSHExecSuccess {
      sshProcessEvidenceHandler?(request.paneContentID, request.generation, .execSucceeded)
    }
    return .running(request.paneContentID)
  }

  func reportSSHExecSucceeded(_ paneContentID: PaneContentID) {
    guard let generation = sshGenerations[paneContentID] else { return }
    sshProcessEvidenceHandler?(paneContentID, generation, .execSucceeded)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] { return host }
    let host = NSView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {}
  func blur(_ paneContentID: PaneContentID) {}
  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func preflightClose(_ paneContentID: PaneContentID, reason: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    onPreflight?()
    preflightedPaneContentIDs.append(paneContentID)
    if notRunningPaneIDs.contains(paneContentID) {
      return .notRunning(paneContentID)
    }
    guard let prompt = closePrompts[paneContentID] else {
      return .closed(paneContentID)
    }
    switch reason {
    case .userConfirmed(let confirmationID) where confirmationID == prompt.id:
      return .closed(paneContentID)
    case .userRequested, .userConfirmed:
      return .requiresConfirmation(prompt)
    case .paneDestroyed, .runtimeFailed:
      return .closed(paneContentID)
    }
  }
  func terminateChild(_ paneContentID: PaneContentID) {
    onTerminate?()
    onTerminatePane?(paneContentID)
    terminatedPaneContentIDs.append(paneContentID)
  }
  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
    destroyedPaneContentIDs.append(paneContentID)
  }
  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    handles.contains(paneContentID)
      ? TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
      : nil
  }
}

private func workspaceTabClosePrompt(for paneID: PaneContentID) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: "workspace-tab-close-\(paneID.rawValue)",
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}
