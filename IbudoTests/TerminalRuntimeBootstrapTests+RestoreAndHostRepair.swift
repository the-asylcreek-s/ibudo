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
extension TerminalRuntimeBootstrapTests {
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

  func testWorkspaceLaunchSendsSameUnreadableCWDFromEitherView() throws {
    let cwd = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o100])
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cwd.path)
      try? FileManager.default.removeItem(at: cwd)
    }
    for isForwarded in [false, true] {
      let adapter = RecordingBootstrapTerminalRuntimeAdapter()
      let bootstrap = TerminalRuntimeBootstrap(
        registry: TerminalRuntimeRegistry(adapter: adapter), defaultTerminalCWD: "/fallback",
        isForwarded: isForwarded)
      bootstrap.workspaceIDProvider = { _ in "workspace" }
      bootstrap.prepare(Self.restoredPane(id: "pane", displayIndex: 1, requestedCWD: cwd.path), in: "tab")
      XCTAssertEqual(adapter.prepareRequests.first?.requestedCWD, cwd.path)
    }
  }

  func testWorkspaceLaunchLeavesInheritedCWDValidationToServer() throws {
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
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, invalidCWD)
    XCTAssertNil(try lines.record(named: "terminal.cwd.invalid_fallback"))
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

  func testRestoredTerminalPreparationSelectsFallbackCWDWithoutClaimingShellChanged() throws {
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

    XCTAssertNil(try lines.record(named: "terminal.restore.cwd_fallback"))
    XCTAssertNil(try lines.record(named: "terminal.restore.launch"))

    let preparationRecords = try lines.records(named: "terminal.restore.prepare")
    XCTAssertEqual(preparationRecords.count, 2)
    XCTAssertFalse(String(describing: preparationRecords).contains("CUSTOM_VALUE"))
    XCTAssertFalse(String(describing: preparationRecords).contains("SAFE_FLAG"))

    XCTAssertTrue(try activityEventStore.recent(limit: 10).isEmpty)
  }

  func testRestoredPreparationDiagnosticsDoNotIncludeRawEnvironmentOrCommandText() throws {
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

    let preparationFailure = try XCTUnwrap(lines.record(named: "terminal.restore.prepare_failed"))
    let attributes = try XCTUnwrap(preparationFailure["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-restored")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-restored-secret")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "terminalRuntimeUnavailable")
    XCTAssertNil(attributes["environment"])
    XCTAssertNil(attributes["command_text"])
    XCTAssertFalse(String(describing: preparationFailure).contains("raw-secret"))
    XCTAssertFalse(String(describing: preparationFailure).contains("SECRET_TOKEN"))

    let event = try XCTUnwrap(try activityEventStore.recent(limit: 1).first?.draft)
    XCTAssertEqual(event.eventType, "terminal.restore.prepare.failed")
    XCTAssertEqual(event.context.workspaceTabID, "tab-restored")
    XCTAssertEqual(event.context.paneID, "pane-restored-secret")
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["command_text"])
    XCTAssertNil(event.metadata["SECRET_TOKEN"])
  }

  func testRestoredPreparationTracesDoNotRequireActivityEventStore() throws {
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

    XCTAssertNil(try lines.record(named: "terminal.restore.cwd_fallback"))
    XCTAssertNotNil(try lines.record(named: "terminal.restore.prepare"))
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

  func testTerminalHostReplacesPlaceholderAfterAsynchronousPreparation() {
    for repairThroughCoordinator in [false, true] {
      let adapter = RecordingBootstrapTerminalRuntimeAdapter()
      let registry = TerminalRuntimeRegistry(adapter: adapter)
      let repairCoordinator = TerminalHostRepairCoordinator()
      let paneID = PaneContentID("pane-delayed")
      let otherPaneID = PaneContentID("pane-focused")
      _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: otherPaneID))
      let delayed = TerminalHostContainerView(
        registry: registry, repairCoordinator: repairCoordinator,
        paneContentID: paneID, isFocused: false)
      delayed.setFrameSize(NSSize(width: 640, height: 480))
      let placeholder = delayed.subviews.first
      let focused = TerminalHostContainerView(
        registry: registry, paneContentID: otherPaneID, isFocused: true)
      let window = NSWindow(
        contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let root = NSView()
      window.contentView = root
      root.addSubview(delayed)
      root.addSubview(focused)
      let focusBeforePreparation = adapter.focusedPaneContentIDs

      _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: paneID))
      let prepared = adapter.hostView(for: paneID)
      XCTAssertNotIdentical(delayed.subviews.first, prepared)

      if repairThroughCoordinator {
        repairCoordinator.repairHost(for: paneID)
      } else {
        delayed.update(paneContentID: paneID, isFocused: false)
      }

      XCTAssertIdentical(delayed.subviews.first, prepared)
      XCTAssertNil(placeholder?.superview)
      XCTAssertEqual(adapter.renderingVisibility[paneID], true)
      XCTAssertEqual(
        adapter.resizeRequests.filter { $0.paneContentID == paneID }.last?.size,
        CGSize(width: 640, height: 480))
      XCTAssertEqual(adapter.focusedPaneContentIDs, focusBeforePreparation)
      XCTAssertEqual(registry.focusedPaneID, otherPaneID)
    }
  }

  func testTerminalRenderingVisibilityFollowsTabSelectionAndWindowAttachment() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))
    let host = TerminalHostContainerView(
      registry: registry, paneContentID: "pane-1", isFocused: false)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    XCTAssertEqual(adapter.renderingVisibility["pane-1"], false)
    window.contentView = host
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], true)
    host.update(paneContentID: "pane-1", isFocused: false, isVisible: false)
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], false)
    host.update(paneContentID: "pane-1", isFocused: false, isVisible: true)
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], true)
    window.contentView = nil
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], false)
  }

  func testDetachedStaleHostDoesNotHideTerminalReparentedToAnotherHost() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))
    let oldHost = TerminalHostContainerView(
      registry: registry, paneContentID: "pane-1", isFocused: false)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let root = NSView()
    window.contentView = root
    root.addSubview(oldHost)
    let replacement = TerminalHostContainerView(
      registry: registry, paneContentID: "pane-1", isFocused: false)
    root.addSubview(replacement)
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], true)

    oldHost.removeFromSuperview()
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], true)
  }

  /// Moving a pane's last tab into another slot's edge: SwiftUI mounts a copy of a surviving
  /// host, the copy takes the terminal on entering the window, then leaves still holding it.
  func testHostLeavingTheWindowHandsTerminalBackToMountedHost() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let repairCoordinator = TerminalHostRepairCoordinator()
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let root = NSView()
    window.contentView = root
    let mounted = TerminalHostContainerView(
      registry: registry, repairCoordinator: repairCoordinator, paneContentID: "pane-1",
      isFocused: false)
    root.addSubview(mounted)
    let copy = TerminalHostContainerView(
      registry: registry, repairCoordinator: repairCoordinator, paneContentID: "pane-1",
      isFocused: false)
    root.addSubview(copy)
    let terminal = adapter.hostView(for: "pane-1")
    XCTAssertIdentical(terminal.superview, copy)

    copy.removeFromSuperview()

    let handedBack = expectation(description: "terminal back in the mounted host")
    Task { @MainActor in
      if terminal.superview === mounted { handedBack.fulfill() }
    }
    wait(for: [handedBack], timeout: 2)
    XCTAssertEqual(adapter.renderingVisibility["pane-1"], true)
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

}
