import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapNvimTests {
  func testOpenFileInIbudoDispatchesPreviewForCurrentBufferSelectedAndExplicitPaths() async throws {
    let directory = try runtimeTemporaryDirectory()
    let currentFile = directory.appendingPathComponent("current.swift")
    let bufferFile = directory.appendingPathComponent("buffer.swift")
    let explicitFile = directory.appendingPathComponent("nested/explicit.swift")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: explicitFile.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try "current\n".write(to: currentFile, atomically: true, encoding: .utf8)
    try "buffer\n".write(to: bufferFile, atomically: true, encoding: .utf8)
    try "explicit\n".write(to: explicitFile, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      currentFilePath: currentFile.path,
      bufferFilePaths: [bufferFile.path]
    )

    let currentResult = openFileInIbudo(
      runtime, path: currentFile.path, sourceLabel: "current_buffer")
    let bufferResult = openFileInIbudo(runtime, path: bufferFile.path, sourceLabel: "selection")
    let explicitResult = openFileInIbudo(
      runtime,
      path: explicitFile.path,
      sourceLabel: "explicit_path"
    )

    XCTAssertEqual(
      currentResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      bufferResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      explicitResult, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      observedActions.map(\.id), ["file_preview.open", "file_preview.open", "file_preview.open"])
    XCTAssertEqual(
      Self.observedPaths(observedActions), [currentFile.path, bufferFile.path, explicitFile.path])
    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count
        == 3
    }
  }

  func testOpenFileInIbudoUsesTheRegisteredPaneSplitAfterFocusMoves() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("from-nvim.swift")
    try "preview\n".write(to: url, atomically: true, encoding: .utf8)
    let runtime = try Self.runtime()
    let store = runtime.workspaceTabStore
    let initial = try XCTUnwrap(store.selectedTab)
    let left = try XCTUnwrap(initial.focusState.selectedPaneContentID)
    guard case .created(let source) = store.createLocalTerminalPane(in: initial.id) else {
      return XCTFail("Could not create nvim terminal")
    }
    let layout = SessionRestoreFixture.layoutState(
      paneIDs: [left, source], slotIDs: ["left", "right"])
    guard case .applied = store.applyBonsplitLayoutSnapshot(layout, to: initial.id) else {
      return XCTFail("Could not create two splits")
    }
    _ = store.selectPaneContent(source, in: initial.id)
    registerProvider(runtime: runtime, paneID: source, directory: directory)
    let nvimContext = runtime.currentActionContextSnapshot()
    _ = store.selectPaneContent(left, in: initial.id)
    _ = runtime.paneCreateServer

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(url.path)]),
      context: nvimContext)
    guard case .succeeded = result else { return XCTFail("Could not open nvim preview") }
    try await waitForPaneArrival {
      store.selectedTab?.paneContents.contains { $0.kind == .filePreview } == true
    }
    // The command names the nvim pane, not the pane the keyboard is on.
    XCTAssertEqual(runtime.paneCreateServer.received.map(\.sourcePaneID), [source.rawValue])
    XCTAssertEqual(runtime.paneCreateServer.received.map(\.placement), ["sameSlot"])
    let tab = try XCTUnwrap(store.selectedTab)
    let preview = try XCTUnwrap(tab.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(
      tab.layoutState.slotRecords.first { $0.id == "right" }?.contentIDs, [source, preview.id])
  }

  func testOpenFileInIbudoNormalizesAndFocusesExistingPreviewWithoutDuplicate() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let requestedFile = directory.appendingPathComponent("nested/../repeat.swift")
    let normalizedFile = directory.appendingPathComponent("repeat.swift")
    try "repeat\n".write(to: normalizedFile, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)

    let first = openFileInIbudo(runtime, path: requestedFile.path, sourceLabel: "path_under_cursor")
    try await waitForPaneArrival {
      runtime.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview } == true
    }
    let previewPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview }
    )
    let second = openFileInIbudo(
      runtime, path: normalizedFile.path, sourceLabel: "path_under_cursor")
    try await waitForPaneArrival {
      runtime.paneCreateServer.received.count == 2
        && runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID == previewPane.id
    }

    XCTAssertEqual(
      first, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(
      second, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo")))
    XCTAssertEqual(observedActions.map(\.id), ["file_preview.open", "file_preview.open"])
    XCTAssertEqual(Self.observedPaths(observedActions), [normalizedFile.path, normalizedFile.path])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .filePreview }.count,
      1
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, previewPane.id)
  }

  func testOpenFileInIbudoPropagatesAMissingSessionStreamWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("unavailable.swift")
    try "unavailable\n".write(to: fileURL, atomically: true, encoding: .utf8)
    var observedActions: [ActionRequest] = []
    let runtime = try Self.runtime(postDispatchObserver: { request, _ in
      observedActions.append(request)
    })
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(fileURL.path)]),
      context: runtime.currentActionContext())

    Self.expectUnavailable(result, code: "session_stream_unavailable")
    XCTAssertEqual(observedActions.map(\.id), ["file_preview.open"])
    XCTAssertEqual(Self.observedPaths(observedActions), [fileURL.path])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoTargetsAddressedNonSelectedWorkspaceTab() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("addressed.swift")
    try "addressed\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let runtime = try Self.runtime()
    let selectedTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    guard case .created(let addressedTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected workspace tab creation to succeed")
    }
    let addressedTab = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first { $0.id == addressedTabID })
    let addressedPaneID = try XCTUnwrap(addressedTab.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: addressedPaneID, directory: directory)
    XCTAssertEqual(runtime.workspaceTabStore.selectTab(selectedTabID), .selected(selectedTabID))
    runtime.localControlRuntimeIdentity.recordContextMutation(from: runtime.workspaceStore)
    let address = try Self.localControlAddress(
      workspace: try XCTUnwrap(runtime.workspaceStore.selectedWorkspace?.id),
      tab: addressedTabID,
      pane: addressedPaneID,
      appBootID: runtime.localControlRuntimeIdentity.appBootID,
      contextGeneration: runtime.localControlRuntimeIdentity.contextGeneration
    )
    _ = runtime.paneCreateServer
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: runtime.workspaceStore,
        identity: runtime.localControlRuntimeIdentity
      ),
      dispatcher: runtime.commandRoutingRuntime.dispatcher
    )

    let response = bridge.dispatch(
      requestID: "nvim-preview-addressed-tab",
      address: address,
      kind: .run,
      request: ActionRequest(
        id: "tool.nvim.open_file_in_ibudo",
        payload: ["path": .string(fileURL.path)]
      )
    )

    XCTAssertTrue(response.ok)
    try await waitForPaneArrival {
      runtime.workspaceTabStore.tabs.first { $0.id == addressedTabID }?.paneContents.contains {
        $0.kind == .filePreview
      } == true
    }
    XCTAssertEqual(response.target?["workspace_tab"], "tab:\(addressedTabID.rawValue)")
    XCTAssertEqual(response.target?["pane"], "pane:\(addressedPaneID.rawValue)")
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, selectedTabID)
    XCTAssertEqual(
      runtime.workspaceTabStore.tabs.first { $0.id == selectedTabID }?.paneContents.filter {
        $0.kind == .filePreview
      }.count,
      0
    )
    let preview = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first { $0.id == addressedTabID }?.paneContents.first {
        $0.kind == .filePreview
      })
    XCTAssertEqual(preview.filePreviewContext?.location.path, fileURL.path)
  }

  func testOpenFileInIbudoRejectsOutOfContextPathWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    let otherDirectory = try runtimeTemporaryDirectory()
    defer {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.removeItem(at: otherDirectory)
    }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let outside = otherDirectory.appendingPathComponent("outside.swift")
    try "outside\n".write(to: outside, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: outside.path)

    Self.expectFailure(result, code: "nvim_path_outside_trusted_context")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsMissingInstanceWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("missing-instance.swift")
    try "missing\n".write(to: fileURL, atomically: true, encoding: .utf8)
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsStaleContextWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1
    )
    let fileURL = directory.appendingPathComponent("stale.swift")
    try "stale\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_stale")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsInstanceMismatchAsMissingInstanceWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let fileURL = directory.appendingPathComponent("preview-mismatch.swift")
    try "mismatch\n".write(to: fileURL, atomically: true, encoding: .utf8)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let staleContext = runtime.currentActionContext()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-2",
        bufferFilePaths: [fileURL.path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: [.openFileInCurrentWindow],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(fileURL.path)]),
      context: staleContext
    )

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsSSHPaneWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let fileURL = directory.appendingPathComponent("ssh.swift")
    try "ssh\n".write(to: fileURL, atomically: true, encoding: .utf8)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: fileURL.path)

    Self.expectUnavailable(result, code: "nvim_instance_missing")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testOpenFileInIbudoRejectsInvalidPathWithoutMutation() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try Self.runtime()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let stateBefore = Self.state(runtime)

    let result = openFileInIbudo(runtime, path: "ssh://prod/repo/file.swift")

    Self.expectFailure(result, code: "invalid_nvim_path")
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  private func openFileInIbudo(
    _ runtime: IbudoRuntime,
    path: String,
    sourceLabel: String? = nil
  ) -> ActionDispatchResult {
    _ = runtime.paneCreateServer
    var payload: [String: ActionPayload] = ["path": .string(path)]
    if let sourceLabel {
      payload["source_label"] = .string(sourceLabel)
    }
    return runtime.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: payload),
      context: runtime.currentActionContext()
    )
  }

  private static func observedPaths(_ actions: [ActionRequest]) -> [String] {
    actions.compactMap { request in
      guard case .string(let path) = request.payload["path"] else {
        return nil
      }
      return path
    }
  }

  private static func localControlAddress(
    workspace: WorkspaceID,
    tab: WorkspaceTabID,
    pane: PaneContentID,
    appBootID: String,
    contextGeneration: Int
  ) throws -> LocalControlAddress {
    let envelope: [String: Any] = [
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "decode-address",
      "source": ["kind": "helper", "tool": "tests"],
      "address": [
        "window": "window:main",
        "workspace": "workspace:\(workspace.rawValue)",
        "workspace_tab": "tab:\(tab.rawValue)",
        "pane": "pane:\(pane.rawValue)",
        "origin_workspace": "workspace:\(workspace.rawValue)",
        "origin_workspace_tab": "tab:\(tab.rawValue)",
        "origin_pane": "pane:\(pane.rawValue)",
        "app_boot_id": appBootID,
        "context_generation": contextGeneration,
      ],
      "intent": ["kind": "app.ping"],
    ]
    let data = try JSONSerialization.data(withJSONObject: envelope)
    return try XCTUnwrap(LocalControlRequest.decode(from: data).address)
  }

}
