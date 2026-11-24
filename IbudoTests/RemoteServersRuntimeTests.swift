import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import XCTest

@MainActor
final class RemoteServersRuntimeTests: XCTestCase {
  func testChangeWaitReloadsTheListFromItsReplyRevision() async throws {
    let transport = Stub()
    let runtime = RemoteServersRuntime(client: .init(transport: transport))
    let watching = Task { await runtime.observe() }
    defer { watching.cancel() }

    for _ in 0..<100 {
      if runtime.snapshot?.servers.first?.status == .offline { break }
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(runtime.snapshot?.servers.first?.status, .offline)
    XCTAssertEqual(runtime.snapshot?.servers.first?.reason?.code, "connection_lost")
    let revisions = await transport.waitRevisions
    XCTAssertEqual(revisions.first, 8)
  }

  func testLostAddReplyChecksForTheSavedProfileWithoutResending() async throws {
    let transport = Stub()
    let runtime = RemoteServersRuntime(client: .init(transport: transport))
    try await runtime.add(profileID: Stub.profileID)
    let addRequests = await transport.addRequests
    XCTAssertEqual(addRequests, 1)
  }

  func testOfflineRotationAndConflictReplaceTheGraphWithoutClosingTerminals() async throws {
    let remoteID = "mini-installation"
    let old = ServerIdentity(serverID: remoteID, epoch: "old")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let first = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: old)
    let next = SessionPersistenceTransport(
      replies: [
        .unavailable("storage_bootstrap_required"), .layout("after-rotation", rows), .conflict,
        .layout("after-conflict", rows),
      ], identity: old)
    let viewer = SessionPersistenceTransport(replies: [])
    var reads = 0
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      reads += 1
      return try await Self.load(reads == 1 ? first : next, epoch: epoch)
    }
    var adapters: [RecordingClosePolicyTerminalRuntimeAdapter] = []
    var terminations: [PaneContentID] = []
    configure(runtime) { connection in
      guard case .forwarded = connection else {
        XCTFail("A remote graph must use a forwarded connection")
        return RecordingClosePolicyTerminalRuntimeAdapter()
      }
      let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
      adapter.onTerminate = { _ in XCTFail("Retiring a graph terminated a shell") }
      adapter.onTerminate = { terminations.append($0) }
      adapters.append(adapter)
      return adapter
    }
    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: old), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let previous = try XCTUnwrap(runtime.graph(for: remoteID))
    let selected = ServerResourceReference(serverID: remoteID, resourceID: "base")
    assertSuccess(runtime.dispatchSwitcherAction(.select(selected), confirmation: .none))
    XCTAssertTrue(runtime.activeGraph === previous)
    let surface = try XCTUnwrap(previous.selectedSurface())
    XCTAssertEqual(adapters[0].prepareRequests.first?.remoteCWD, "/repo")
    XCTAssertTrue(adapters[0].prepareRequests.allSatisfy { $0.environment.isEmpty })

    runtime.apply(try listing(savedID, owner: old, connected: false), identity: viewer.identity)
    XCTAssertTrue(runtime.activeGraph === previous)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .offline)
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    XCTAssertEqual(
      previous.dispatch(ActionRequest(id: "workspace.create")),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertNotEqual(surface.performSplitRight(targetPaneContentID: "pane-a"), .succeeded)
    XCTAssertEqual(previous.workspaceStore.selectedTabStore.selectedTab?.paneContents.count, 2)
    assertSuccess(
      previous.dispatch(
        ActionRequest(
          id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-b")])))
    let oldCalls = await first.submissions.map(\.method)
    XCTAssertEqual(oldCalls, ["read"])

    runtime.apply(
      try listing(savedID, owner: old, socket: "/fixture/rotated.sock"), identity: viewer.identity)
    let blocked = WorkspaceSwitcherSection.Status.unavailable(
      reason: "Open Ibudo on Mini to prepare its workspace storage.")
    try await waitUntil { runtime.workspaceSections.first?.status == blocked }
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    try await runtime.retry(serverID: remoteID)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let reconnected = try XCTUnwrap(runtime.graph(for: remoteID))
    XCTAssertNotEqual(reconnected.id, previous.id)
    XCTAssertTrue(runtime.activeGraph === reconnected)
    XCTAssertEqual(reconnected.tabStripModel.selectedTabID, "tab-b")
    XCTAssertEqual(Set(adapters[0].destroyedPaneContentIDs), ["pane-a", "pane-b", "pane-c"])
    XCTAssertTrue(adapters[0].closeRequests.isEmpty)
    XCTAssertNil(runtime.graph(for: viewer.identity.serverID))

    assertSuccess(reconnected.dispatch(ActionRequest(id: "workspace.create")))
    XCTAssertEqual(adapters[1].prepareRequests.last?.requestedCWD, "/remote-home")
    XCTAssertNil(adapters[1].prepareRequests.last?.remoteCWD)
    try await waitUntil {
      runtime.workspaceSections.first?.status == .connected
        && runtime.graph(for: remoteID)?.id != reconnected.id
    }
    let rebuilt = try XCTUnwrap(runtime.graph(for: remoteID))
    XCTAssertEqual(rebuilt.workspaceStore.workspaces.count, 1)
    XCTAssertEqual(rebuilt.tabStripModel.selectedTabID, "tab-b")
    let newCalls = await next.submissions
    XCTAssertEqual(newCalls.map(\.method), ["read", "read", "replace", "read"])
    XCTAssertEqual(newCalls[2].revision, "after-rotation")

    runtime.apply(try listing(nil, owner: old), identity: viewer.identity)
    XCTAssertNil(runtime.graph(for: remoteID))
    XCTAssertNil(runtime.activeServerID)
    XCTAssertNil(runtime.activeGraph)
    XCTAssertTrue(terminations.isEmpty)
    XCTAssertTrue(runtime.workspaceSections.isEmpty)
    XCTAssertEqual(Set(adapters[2].destroyedPaneContentIDs), ["pane-a", "pane-b", "pane-c"])
    let localCalls = await viewer.submissions
    XCTAssertTrue(localCalls.isEmpty)
  }

  func testForwardedDispatchRefusesTheLocalHandlersAndService() async throws {
    var rows = try SessionRestoreFixture.validTwoTabRows()
    let terminalRow = try XCTUnwrap(rows.paneTabs.last)
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(terminalRow.payload.utf8)) as? [String: Any])
    payload["kind"] = PaneKind.browser.rawValue
    rows.paneTabs[rows.paneTabs.count - 1] = SessionPaneTabRow(
      id: terminalRow.id, workspaceTabID: terminalRow.workspaceTabID,
      position: terminalRow.position, kind: PaneKind.browser.rawValue,
      payload: String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self),
      updatedAt: terminalRow.updatedAt)
    let transport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("renamed"),
    ])
    let localTransport = LocalRequestSpy()
    let settingsOpened = expectation(description: "Settings uses the app handler")
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: localTransport)),
      shellActions: ShellActionHandlers(
        openCommandPalette: ShellActionHandlers.unavailable.openCommandPalette,
        copyActionContext: ShellActionHandlers.unavailable.copyActionContext,
        openSettings: { _ in
          settingsOpened.fulfill()
          return .succeeded(ActionDispatchReceipt(actionID: "settings.open"))
        }))
    let localDispatcher = local.commandRoutingRuntime.dispatcher
    let runtime = RemoteServersRuntime(client: .init(transport: localTransport)) { _, epoch in
      try await Self.load(transport, epoch: epoch)
    }
    local.remoteServers = runtime
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    runtime.apply(
      try listing(UUID(), owner: transport.identity),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let remote = try XCTUnwrap(runtime.graph(for: transport.identity.serverID))
    assertSuccess(
      runtime.dispatchSwitcherAction(
        .select(ServerResourceReference(serverID: remote.serverID, resourceID: "base")),
        confirmation: .none))
    let localSidebarBefore = local.workspaceTabStore.selectedTab?.sidebarState
    let remoteSidebarBefore = remote.workspaceStore.selectedTabStore.selectedTab?.sidebarState

    assertSuccess(
      localDispatcher.dispatch(
        ActionRequest(id: "settings.open"), context: remote.actionContext()))
    await fulfillment(of: [settingsOpened], timeout: 1)
    let chooserID: ActionID = "file_preview.choose_local_file"
    XCTAssertTrue(localDispatcher.registry.contains(id: chooserID))
    XCTAssertFalse(remote.actionRegistry.contains(id: chooserID))
    let chooser = try await localDispatcher.dispatchAsync(
      ActionRequest(id: chooserID), context: remote.actionContext())
    XCTAssertEqual(chooser, .unavailable(ForwardedWorkspaceGraph.unsupportedAction))
    let ssh = try await localDispatcher.dispatchAsync(
      ActionRequest(id: "ssh.connect_profile", payload: ["profile_id": .string(UUID().uuidString)]),
      context: remote.actionContext())
    XCTAssertEqual(ssh, .unavailable(.init(
      reason: "Update Ibudo on the remote server.", diagnosticCode: "remote_workspace_update_required")))
    XCTAssertEqual(local.workspaceTabStore.selectedTab?.sidebarState, localSidebarBefore)
    XCTAssertEqual(
      remote.workspaceStore.selectedTabStore.selectedTab?.sidebarState, remoteSidebarBefore)
    let localCalls = await localTransport.requests
    let remoteCalls = await transport.submissions.map(\.method)
    XCTAssertEqual(localCalls, 0)
    XCTAssertEqual(remoteCalls, ["read"])

    assertSuccess(remote.dispatch(ActionRequest(id: "workspace.create")))
    try await remote.sessionWriter.finishSaving()
    let saved = await transport.submissions.last?.snapshot
    XCTAssertEqual(saved?.paneTabs.first { $0.id == terminalRow.id }?.kind, PaneKind.browser.rawValue)
  }

  func testOffMainDispatchRefusesDisplayedOrExplicitRemoteGraph() async throws {
    let (local, remote, _) = try await localControlFixture()
    let dispatcher = local.actionDispatcher
    let request = ActionRequest(id: "workspace_tab.create")
    let context = remote.actionContext()
    let localTabs = local.selectedWorkspaceTabStore.tabs.map(\.id)
    let remoteTabs = remote.tabStripModel
    let unavailable = ActionUnavailable(
      reason: "Workspace actions must run on the main thread.",
      diagnosticCode: "workspace_runtime_off_main_thread")

    let (result, availability, localAvailability) = await Task.detached {
      (
        dispatcher.dispatch(request, context: context),
        dispatcher.availability(request, context: context),
        RemoteServersRuntime.$actionTarget.withValue(.local) {
          dispatcher.availability(request, context: context)
        }
      )
    }.value
    XCTAssertEqual(result, .unavailable(unavailable))
    XCTAssertEqual(availability, .unavailable(unavailable))
    XCTAssertEqual(localAvailability, .available)

    local.remoteServers.activateLocal()
    let explicitRemote = await Task.detached {
      RemoteServersRuntime.$actionTarget.withValue(.forwarded(remote)) {
        dispatcher.dispatch(request, context: context)
      }
    }.value
    XCTAssertEqual(explicitRemote, .unavailable(unavailable))
    XCTAssertEqual(local.selectedWorkspaceTabStore.tabs.map(\.id), localTabs)
    XCTAssertEqual(remote.tabStripModel, remoteTabs)
  }

  func testLocalControlUsesActiveWorkspaceNumbersAndOwningTabIDs() async throws {
    let (local, remote, endpoint) = try await localControlFixture()
    let identity = local.localControlRuntimeIdentity
    XCTAssertEqual(remote.tabStripModel.selectedTabID, "tab-b")
    XCTAssertEqual(local.selectedWorkspaceTabStore.selectedTabID, "tab-a")

    let requests: [(String, String, WorkspaceID)] = [
      ("workspace.next", "workspace:active", "base"),
      ("workspace.select", "workspace:#2", "project"),
      ("workspace.previous", "workspace:active", "base"),
      ("workspace.previous", "workspace:active", "project"),
    ]
    for (id, selector, expected) in requests {
      let request = LocalControlEndpointTests.request(
        address: [
          "workspace": selector, "origin_workspace": "workspace:base",
          "origin_workspace_tab": "tab:tab-a", "app_boot_id": identity.appBootID,
          "context_generation": identity.contextGeneration,
        ],
        intent: ["kind": "action.run", "action_id": id])
      let data = try JSONSerialization.data(withJSONObject: request)
      let response = try await JSONDecoder.localControl.decode(
        LocalControlResponse.self, from: endpoint.handleAsync(data))
      XCTAssertTrue(response.ok, "\(id): \(String(describing: response.error))")
      XCTAssertEqual(remote.workspaceStore.selectedWorkspaceID, expected)
      XCTAssertEqual(local.workspaceStore.selectedWorkspaceID, "base")
    }
    let localTabs = local.selectedWorkspaceTabStore
    guard case .created(let localOnlyTab) = localTabs.createTab() else {
      return XCTFail("Could not create a local-only tab")
    }
    localTabs.selectTab("tab-a")
    XCTAssertNil(remote.workspaceStore.workspace(containingTabID: localOnlyTab))
    let request = LocalControlEndpointTests.request(
      address: [
        "workspace_tab": LocalControlHandle.tab(localOnlyTab.rawValue).rawValue,
        "origin_workspace": "workspace:base", "origin_workspace_tab": "tab:tab-a",
        "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
      ],
      intent: ["kind": "action.run", "action_id": "workspace_tab.select"])
    let data = try JSONSerialization.data(withJSONObject: request)
    let response = try await JSONDecoder.localControl.decode(
      LocalControlResponse.self, from: endpoint.handleAsync(data))
    XCTAssertTrue(response.ok, String(describing: response.error))
    XCTAssertEqual(localTabs.selectedTabID, localOnlyTab)
    XCTAssertEqual(remote.tabStripModel.selectedTabID, "tab-b")
    XCTAssertTrue(local.remoteServers.activeGraph === remote)
  }

  func testLocalControlDeleteConfirmationIsBoundToServerOwner() async throws {
    let (local, remote, endpoint) = try await localControlFixture()
    let identity = local.localControlRuntimeIdentity
    let address: [String: Any] = [
      "workspace": "workspace:project", "workspace_tab": "tab:tab-b",
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
    ]
    var intent = ["kind": "action.run", "action_id": "workspace.delete"]
    let request = LocalControlEndpointTests.request(address: address, intent: intent)
    let data = try JSONSerialization.data(withJSONObject: request)
    let challenge = try await JSONDecoder.localControl.decode(
      LocalControlResponse.self, from: endpoint.handleAsync(data))
    XCTAssertTrue(challenge.ok)
    XCTAssertEqual(challenge.data?["status"], .string("confirmation_required"))
    guard case .string(let token) = challenge.data?["confirmation_token"] else {
      return XCTFail("Missing confirmation token")
    }

    local.remoteServers.activateLocal()
    intent["confirmation_token"] = token
    let replay = LocalControlEndpointTests.request(address: address, intent: intent)
    let replayData = try JSONSerialization.data(withJSONObject: replay)
    let response = try await JSONDecoder.localControl.decode(
      LocalControlResponse.self, from: endpoint.handleAsync(replayData))
    XCTAssertEqual(response.error?.code, .invalidConfirmation)
    XCTAssertEqual(response.error?.diagnosticCode, "confirmation_token_mismatch")
    XCTAssertEqual(local.workspaceStore.workspaces.map(\.id), ["base", "project"])
    XCTAssertEqual(remote.workspaceStore.workspaces.map(\.id), ["base", "project"])
  }

  func testLocalTerminalExitKeepsRemoteFocusUntilReturningToThisMac() async throws {
    let localAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, remote, _) = try await localControlFixture(localAdapter: localAdapter)
    let localSurface = try TerminalRuntimeClosePolicyTests.selectedSurface(local)
    let localFocusBeforeExit = localAdapter.focusedPaneContentIDs
    local.focusActiveWorkspace(in: nil)
    XCTAssertEqual(remote.actionContext().keyboardOwnerPane?.id, "project-pane")

    localAdapter.emitProcessExit("base-pane", status: .exited(code: 0))

    let replacement = try XCTUnwrap(
      local.selectedWorkspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertNotEqual(replacement, "base-pane")
    XCTAssertEqual(localAdapter.prepareRequests.last?.paneContentID, replacement)
    XCTAssertEqual(TerminalRuntimeClosePolicyTests.surfacePaneContentIDs(localSurface), [replacement])
    XCTAssertEqual(localAdapter.focusedPaneContentIDs, localFocusBeforeExit)
    XCTAssertNotEqual(local.paneKeyboardOwner(in: "tab-a"), replacement)
    XCTAssertEqual(remote.actionContext().keyboardOwnerPane?.id, "project-pane")
    XCTAssertEqual(remote.terminalRuntimeRegistry.focusedPaneID, "project-pane")

    local.remoteServers.activateLocal()
    local.focusActiveWorkspace(in: nil)

    XCTAssertEqual(localAdapter.focusedPaneContentIDs.last, replacement)
    XCTAssertEqual(local.paneKeyboardOwner(in: "tab-a"), replacement)
  }

  private func localControlFixture(
    localAdapter: RecordingClosePolicyTerminalRuntimeAdapter = .init(),
    localTransport: LocalRequestSpy = .init(), remoteTransport: SessionPersistenceTransport? = nil,
    methods: Set<String> = [], snippetsService: (any ServerSnippetsServing)? = nil,
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in }
  ) async throws -> (
    IbudoRuntime, ForwardedWorkspaceGraph, LocalControlEndpoint
  ) {
    let rows = try twoWorkspaceRows()
    let transport = remoteTransport ?? SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: rows))
    ])
    let trace = RuntimeTraceRecorder(lineSink: { _ in })
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(), openSnippetEditor: openSnippetEditor,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: localTransport)),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/local-home")
        .plan(from: rows, restoreOnStartup: .lastSession),
      terminalRuntimeAdapterFactory: { _, _, _ in localAdapter }, snippetsService: snippetsService)
    let servers = RemoteServersRuntime(client: .init(transport: localTransport)) { _, epoch in
      try await Self.load(transport, epoch: epoch, methods: Array(methods))
    }
    local.remoteServers = servers
    configure(servers) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    servers.apply(
      try listing(UUID(), owner: transport.identity),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let remote = try XCTUnwrap(servers.graph(for: transport.identity.serverID))
    let second = ServerResourceReference(serverID: remote.serverID, resourceID: "project")
    assertSuccess(servers.dispatchSwitcherAction(.select(second), confirmation: .none))

    let identity = local.localControlRuntimeIdentity
    let endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: local.workspaceStore, bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: local.workspaceStore, identity: identity),
        dispatcher: local.actionDispatcher),
      traceRecorder: LocalControlTraceRecorder(runtimeTraceRecorder: trace, identity: identity),
      remoteServers: { servers })
    return (local, remote, endpoint)
  }

  func testRemoteSSHProfileEditorSaveCreatesOnlyOnOwner() async throws {
    let localTransport = LocalRequestSpy()
    let transport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try twoWorkspaceRows()))
    ])
    let (local, remote, _) = try await localControlFixture(
      localTransport: localTransport, remoteTransport: transport,
      methods: ForwardedWorkspacePanels.profileListMethods.union(["ssh.profiles.create"]))
    await remote.panels.profiles.waitForPendingLoadForTesting()
    let context = remote.actionContext()
    assertSuccess(local.actionDispatcher.dispatch(
      ActionRequest(id: "ssh.open_create_profile_modal"), context: context))
    let state = remote.panels.profileState
    let editor = try XCTUnwrap(state.editor)
    editor.form.displayName = "Remote profile"
    editor.form.address = "fixture.invalid"
    let shell = AppShellView(
      currentActionContext: { context },
      workspaceActionsAvailable: false,
      sshProfilesPanelState: state,
      dispatchAsyncSSHAction: { request, context, confirmation in
        try await local.actionDispatcher.dispatchAsync(
          request, context: context, confirmation: confirmation)
      },
      authorizeSSHCredentialSave: { _, _ in
        XCTFail("Remote profile save attempted viewer credential authorization")
        return .rejected
      })

    await shell.saveSSHProfile(try editor.actionRequest(), editor: editor)?.value

    XCTAssertNil(state.editor)
    let remoteCreates = await transport.profileCreates
    let localRequests = await localTransport.requests
    XCTAssertEqual(remoteCreates, ["Remote profile"])
    XCTAssertEqual(localRequests, 0)
  }

  func testSnippetPanelSwitchDiscardsLateLocalRowsAndEditsOnlyTheOwner() async throws {
    let rows = try twoWorkspaceRows()
    let localTransport = SessionPersistenceTransport(
      replies: [], pauseFirstSubmit: true,
      identity: ServerIdentity(serverID: "local", epoch: "local-process"), snippetTitle: "Local")
    let remoteTransport = SessionPersistenceTransport(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows))], snippetTitle: "Remote")
    let localClient = ServerServiceClient(transport: localTransport)
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: localClient),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() },
      snippetsService: ServerSnippetsService(client: localClient))
    let servers = RemoteServersRuntime(client: localClient) { _, epoch in
      try await Self.load(remoteTransport, epoch: epoch, methods: Self.snippetMethods)
    }
    local.remoteServers = servers
    configure(servers) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    addTeardownBlock { await localTransport.resumeFirstSubmit() }
    await localTransport.waitForFirstSubmit()
    let savedID = UUID()
    servers.apply(
      try listing(savedID, owner: remoteTransport.identity), identity: localTransport.identity)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let remote = try XCTUnwrap(servers.graph(for: remoteTransport.identity.serverID))
    assertSuccess(
      servers.dispatchSwitcherAction(
        .select(.init(serverID: remote.serverID, resourceID: "base")), confirmation: .none))
    XCTAssertTrue(local.snippets.isEmpty)
    try await waitUntil { local.snippets.map(\.title) == ["Remote"] }
    _ = try XCTUnwrap(local.snippets.first)
    XCTAssertEqual(local.snippets.map(\.id.rawValue), ["same-snippet"])

    let edit = ActionRequest(id: "snippet.update", payload: [
      "snippet_id": .string("same-snippet"), "title": .string("Edited remote"), "body": .string("body"),
    ])
    assertSuccess(
      try await local.actionDispatcher.dispatchAsync(edit, context: remote.actionContext()))
    try await waitUntil { local.snippets.map(\.title) == ["Edited remote"] }
    await localTransport.resumeFirstSubmit()
    await localTransport.waitForSnippetObservation()
    XCTAssertEqual(local.snippets.map(\.title), ["Edited remote"])
    servers.apply(
      try listing(savedID, owner: remoteTransport.identity, connected: false),
      identity: localTransport.identity)
    XCTAssertTrue(local.snippets.isEmpty)
    guard case .failed = local.snippetsLoadState else {
      return XCTFail("The offline panel should show an unavailable state")
    }
    let offline = try await local.actionDispatcher.dispatchAsync(edit, context: remote.actionContext())
    XCTAssertEqual(offline, .unavailable(ForwardedWorkspaceGraph.offlineAction))
    servers.activateLocal()
    XCTAssertEqual(local.snippets.map(\.title), ["Local"])
    let localWrites = await localTransport.snippetWrites
    let remoteWrites = await remoteTransport.snippetWrites
    XCTAssertEqual(localWrites, [])
    XCTAssertEqual(remoteWrites, ["Edited remote"])
  }

  func testLateLocalSnippetEditDoesNotOpenAfterSwitchingToRemote() async throws {
    let transport = SessionPersistenceTransport(
      replies: [], identity: .init(serverID: "local", epoch: "local-process"),
      snippetTitle: "Local", pauseSnippetRead: true)
    let intent = SnippetsPanelEditIntentState()
    let (local, remote, _) = try await localControlFixture(
      snippetsService: ServerSnippetsService(client: .init(transport: transport)),
      openSnippetEditor: intent.open)
    let servers = local.remoteServers
    servers.activateLocal()
    await transport.waitForSnippetObservation()

    let tab = local.selectedWorkspaceTabStore
    let originalSidebar = tab.selectedTab?.sidebarState
    let context = local.currentActionContext()
    let edit = Task {
      try await local.actionDispatcher.dispatchAsync(
        ActionRequest(id: "snippet.edit", payload: ["snippet_id": .string("same-snippet")]),
        context: context)
    }
    await transport.waitForFirstSubmit()
    assertSuccess(servers.dispatchSwitcherAction(
      .select(.init(serverID: remote.serverID, resourceID: "base")), confirmation: .none))
    await transport.resumeFirstSubmit()
    _ = try await edit.value

    XCTAssertNil(intent.editor)
    XCTAssertEqual(tab.selectedTab?.sidebarState, originalSidebar)
  }

  private static let snippetMethods = [
    "changes.wait", "snippets.exchange.begin", "snippets.exchange.append",
    "snippets.exchange.submit", "snippets.exchange.status", "snippets.exchange.page",
    "snippets.exchange.release", "snippets.list", "snippets.update",
  ]

  func testRefusedRemoteActionLeavesLocalActivityUnchanged() async throws {
    let (local, remote, _) = try await localControlFixture()
    let servers = local.remoteServers
    servers.apply(
      try listing(UUID(), owner: remote.handshake.cursor.identity, connected: false),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    let before = try local.activityEventStore.recent(limit: 100).map(\.draft.id)
    let request = ActionRequest(id: "workspace_tab.create")
    let context = remote.actionContext()
    let recorder = AppLifecycleLogger.shared
    let appendThroughShortcut = ActionDispatchTraceContext(
      appendActivity: { result, request, context, trace in
        ActivityLaunchRecorder.record(
          result, request: request, context: context,
          store: local.activityEventStore, traceContext: trace)
      })
    for trace in [appActionTraceContext(runtime: local, recorder: recorder), appendThroughShortcut] {
      let result = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
        request, context: context, runtime: local.commandRoutingRuntime, source: "test",
        tracing: trace, showRemoteRefusal: { _ in })
      XCTAssertEqual(result, .unavailable(ForwardedWorkspaceGraph.offlineAction))
    }
    XCTAssertEqual(try local.activityEventStore.recent(limit: 100).map(\.draft.id), before)
  }

  func testRemoteDeletionConfirmsAndTerminatesOnlyItsOrdinaryTerminals() async throws {
    let rows = try twoWorkspaceRows()
    let transport = SessionPersistenceTransport(replies: [
      .layout("online", ServerSessionSnapshot(rows: rows)),
      .layout("reconnected", ServerSessionSnapshot(rows: rows)),
      .mutation("deleted"),
    ])
    let localTransport = LocalRequestSpy()
    let localAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: localTransport)),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/local-home")
        .plan(from: rows, restoreOnStartup: .lastSession),
      terminalRuntimeAdapterFactory: { _, _, _ in localAdapter })
    let servers = RemoteServersRuntime(client: .init(transport: localTransport)) { _, epoch in
      try await Self.load(transport, epoch: epoch)
    }
    local.remoteServers = servers
    let remoteAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    configure(servers) { _ in remoteAdapter }
    let savedID = UUID()
    let localIdentity = ServerIdentity(serverID: "local", epoch: "local-process")
    let owner = transport.identity
    let project = ServerResourceReference(serverID: owner.serverID, resourceID: "project")
    var remoteTerminations: [PaneContentID] = []
    var localTerminations: [PaneContentID] = []
    remoteAdapter.onTerminate = { remoteTerminations.append($0) }
    localAdapter.onTerminate = { localTerminations.append($0) }

    servers.apply(try listing(savedID, owner: owner), identity: localIdentity)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    assertSuccess(servers.dispatchSwitcherAction(.select(project), confirmation: .none))
    servers.apply(
      try listing(savedID, owner: owner, connected: false), identity: localIdentity)
    guard case .unavailable(let unavailableOwner) = servers.workspaceServices else {
      return XCTFail("An offline remote must not select This Mac's services")
    }
    XCTAssertEqual(unavailableOwner, owner.serverID)
    XCTAssertEqual(
      servers.dispatchSwitcherAction(.delete(project), confirmation: .none),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    let offlineGraph = try XCTUnwrap(servers.activeGraph)
    let delete = ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("project")])
    XCTAssertEqual(
      local.actionDispatcher.dispatch(delete, context: offlineGraph.actionContext()),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertTrue(remoteTerminations.isEmpty)
    XCTAssertTrue(localTerminations.isEmpty)
    XCTAssertEqual(offlineGraph.workspaceStore.selectedWorkspaceID, "project")

    servers.apply(try listing(savedID, owner: owner), identity: localIdentity)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let graph = try XCTUnwrap(servers.activeGraph)
    XCTAssertNotEqual(graph.id, offlineGraph.id)
    let stale = RemoteServersRuntime.$actionTarget.withValue(.forwarded(offlineGraph)) {
      local.actionDispatcher.dispatch(delete, context: offlineGraph.actionContext())
    }
    XCTAssertEqual(stale, .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(
      servers.dispatchSwitcherAction(
        .delete(project, graphID: offlineGraph.id), confirmation: .confirmed("busy-terminal")),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    // The row still exists even though the terminal has no renderer or live registry entry.
    graph.terminalRuntimeRegistry.destroy("detached-pane")
    let busy = ActionConfirmationPrompt(
      id: "busy-terminal", title: "Close terminal?", message: "A job is running.",
      destructive: true)
    remoteAdapter.closeResults["project-pane"] = .requiresConfirmation(busy)
    let base = ServerResourceReference(serverID: owner.serverID, resourceID: "base")
    guard case .unavailable = servers.dispatchSwitcherAction(.delete(base), confirmation: .none) else {
      return XCTFail("The remote default workspace must be protected")
    }
    guard case .requiresConfirmation(let prompt) = servers.dispatchSwitcherAction(
      .delete(project, graphID: graph.id), confirmation: .none
    ) else { return XCTFail("The remote busy terminal must require confirmation") }
    XCTAssertTrue(remoteTerminations.isEmpty)
    let captured = try XCTUnwrap(local.commandRoutingRuntime.captureWorkspaceActionTarget())
    let context = graph.actionContext()
    servers.activateLocal()
    XCTAssertTrue(servers.workspaceServices.isLocal)
    let confirmed = RemoteServersRuntime.$actionTarget.withValue(captured) {
      local.actionDispatcher.dispatch(delete, context: context, confirmation: .confirmed(prompt.id))
    }
    assertSuccess(confirmed)
    XCTAssertEqual(Set(remoteTerminations), ["project-pane", "detached-pane"])
    XCTAssertEqual(remoteTerminations.count, 2)
    XCTAssertTrue(localTerminations.isEmpty)
    XCTAssertEqual(graph.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(local.workspaceStore.workspaces.map(\.id), ["base", "project"])
    try await graph.sessionWriter.finishSaving()
    let localCalls = await localTransport.requests
    let saved = await transport.submissions.last?.snapshot
    XCTAssertEqual(localCalls, 0)
    XCTAssertEqual(saved?.workspaces.map(\.id), ["base"])
  }

  private func twoWorkspaceRows() throws -> SessionRowSnapshot {
    try SessionRestoreFixture.rows(
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: "base", position: 1, name: "base", isDefault: true, selectedTabID: "tab-a"),
        SessionRestoreFixture.workspaceRow(
          id: "project", position: 2, name: "Project", selectedTabID: "tab-b"),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "base-pane"),
        SessionRestoreFixture.tabPayload(id: "tab-b", focusedPaneID: "project-pane"),
      ],
      tabWorkspaceIDs: ["base", "project"],
      panes: [
        SessionRestoreFixture.panePayload(id: "base-pane", tabID: "tab-a"),
        SessionRestoreFixture.panePayload(id: "project-pane", tabID: "tab-b"),
        SessionRestoreFixture.panePayload(id: "detached-pane", tabID: "tab-b"),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["base-pane"], slotIDs: ["slot-a"]),
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b", paneIDs: ["project-pane", "detached-pane"],
          slotIDs: ["slot-b", "slot-c"]),
      ])
  }

  // The window asks for the surface from a view whose other inputs do not change between
  // remote tabs, so the lookup itself has to be invalidated or the new tab stays blank.
  func testCreatingARemoteTabInvalidatesTheSurfaceLookup() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let remote = SessionPersistenceTransport(
      replies: [.layout("first", rows), .mutation("created")], identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    configure(runtime) { _ in adapter }
    runtime.apply(try listing(UUID(), owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let graph = try XCTUnwrap(runtime.graph(for: owner.serverID))

    let invalidated = expectation(description: "The surface lookup is asked again")
    let before = withObservationTracking {
      graph.selectedSurface()
    } onChange: {
      invalidated.fulfill()
    }
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.create")))
    await fulfillment(of: [invalidated], timeout: 1)

    let created = try XCTUnwrap(graph.selectedSurface())
    XCTAssertFalse(created === before)
    XCTAssertEqual(created.workspaceTabID, graph.tabStripModel.selectedTabID)
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, created.workspaceTabID)
  }

  // Renaming a workspace changes neither the selection nor the tab strip, so the switcher has
  // nothing else to tell it that the rows changed.
  func testRenamingARemoteWorkspaceInvalidatesTheSwitcher() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "old")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let remote = SessionPersistenceTransport(
      replies: [.layout("first", rows), .mutation("created"), .mutation("renamed")],
      identity: owner)
    let viewer = SessionPersistenceTransport(replies: [])
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    runtime.apply(try listing(UUID(), owner: owner), identity: viewer.identity)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let graph = try XCTUnwrap(runtime.graph(for: owner.serverID))
    // The default workspace cannot be renamed.
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace.create")))
    let workspaceID = try XCTUnwrap(runtime.workspaceSections.first?.workspaces.last?.id)

    let invalidated = expectation(description: "The switcher rows are asked for again")
    withObservationTracking {
      _ = runtime.switcherModel(local: .placeholder)
    } onChange: {
      invalidated.fulfill()
    }
    assertSuccess(
      graph.dispatch(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string(workspaceID.rawValue), "name": .string("Renamed")])))
    await fulfillment(of: [invalidated], timeout: 1)

    XCTAssertEqual(runtime.workspaceSections.first?.workspaces.last?.name, "Renamed")
  }

  func testQuittingWithAnUntouchedEmptyRemoteLayoutDoesNotReplaceIt() async throws {
    let empty = ServerSessionSnapshot(
      windows: [], workspaces: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [])
    for blocksViewState in [false, true] {
      let transport = SessionPersistenceTransport(replies: [.layout("empty", empty)])
      let viewer = LocalRequestSpy()
      let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
        try await Self.load(transport, epoch: epoch)
      }
      let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      if blocksViewState { try Data().write(to: root) }
      runtime.configureWorkspaceLoading(
        viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
        adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
      runtime.apply(
        try listing(UUID(), owner: transport.identity),
        identity: ServerIdentity(serverID: "local", epoch: "local-process"))
      try await waitUntil { runtime.workspaceSections.first?.status == .connected }
      let graph = try XCTUnwrap(runtime.graph(for: transport.identity.serverID))
      XCTAssertEqual(graph.workspaceStore.workspaces.count, 1)

      await runtime.finishWorkspaceSaving()

      let submissions = await transport.submissions.map(\.method)
      XCTAssertEqual(submissions, ["read"])
    }
  }

  func testVersionMismatchSharesCopyAndBlocksGraphCreationAndSaving() async throws {
    let owner = ServerIdentity(serverID: "mini-installation", epoch: "remote-process")
    let viewer = ServerIdentity(serverID: "local", epoch: "local-process")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let remote = SessionPersistenceTransport(replies: [.layout("first", rows)], identity: owner)
    let local = LocalRequestSpy()
    var mismatch = true
    let runtime = RemoteServersRuntime(client: .init(transport: local)) { _, epoch in
      if mismatch { throw ServerServiceError.versionMismatch(.viewerLower) }
      return try await Self.load(remote, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    let id = UUID()
    let addFailure = RemoteServerExplanation(
      error: ServerServiceError.remoteWithPhase(
        code: "viewer_version_lower", message: "", phase: "checkVersion"),
      viewerName: "viewer", remoteName: "Mini")
    XCTAssertEqual(addFailure.message, "Update Ibudo on viewer (this Mac).")
    XCTAssertEqual(addFailure.phase, .checkVersion)
    XCTAssertEqual(
      RemoteServerExplanation(code: "remote_version_lower", remoteName: "Mini").message,
      "Update Ibudo on Mini.")
    XCTAssertEqual(
      RemoteServerExplanation(code: "version_mismatch").message,
      "The Macs use different protocol versions. Update Ibudo on the older Mac.")

    runtime.apply(try listing(id, owner: owner), identity: viewer)
    let blocked = WorkspaceSwitcherSection.Status.unavailable(reason: addFailure.message)
    try await waitUntil { runtime.workspaceSections.first?.status == blocked }
    XCTAssertNil(runtime.graph(for: owner.serverID))
    let failedRow = try XCTUnwrap(runtime.snapshot?.servers.first)
    XCTAssertEqual(runtime.explanation(for: failedRow)?.message, addFailure.message)

    mismatch = false
    try await runtime.retry(serverID: owner.serverID)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let selection = ServerResourceReference(serverID: owner.serverID, resourceID: "base")
    assertSuccess(runtime.dispatchSwitcherAction(.select(selection), confirmation: .none))
    let active = try XCTUnwrap(runtime.activeGraph)

    runtime.apply(
      try listing(id, owner: owner, connected: false, reason: "viewer_version_lower"),
      identity: viewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, blocked)
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    XCTAssertNil(runtime.connectedGraph(for: owner.serverID))
    XCTAssertEqual(
      active.dispatch(ActionRequest(id: "workspace.create")),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))

    await runtime.finishWorkspaceSaving()
    let submissions = await remote.submissions.map(\.method)
    let localRequests = await local.requests
    XCTAssertEqual(submissions, ["read"])
    XCTAssertEqual(localRequests, 0)
  }

  func testRemoveDiscardsAnInFlightLayoutRead() async throws {
    let transport = SessionPersistenceTransport(
      replies: [
        .layout(
          "remote",
          ServerSessionSnapshot(
            windows: [], workspaces: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: []))
      ],
      pauseFirstSubmit: true)
    let viewer = Stub()
    let readFinished = expectation(description: "The removed row's read has finished")
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      defer { readFinished.fulfill() }
      return try await Self.load(transport, epoch: epoch)
    }
    configure(runtime) { _ in
      XCTFail("The removed row's load attempted to build a graph")
      return RecordingClosePolicyTerminalRuntimeAdapter()
    }
    let id = UUID()
    runtime.apply(
      try listing(id, owner: transport.identity),
      identity: ServerIdentity(serverID: "local", epoch: "process"))
    await transport.waitForFirstSubmit()

    try await runtime.remove(id)
    XCTAssertNotEqual(runtime.workspaceSections.first?.status, .loading)
    await transport.resumeFirstSubmit()
    await fulfillment(of: [readFinished], timeout: 5)
    XCTAssertNil(runtime.graph(for: transport.identity.serverID))
  }

  private func configure(
    _ runtime: RemoteServersRuntime,
    adapter: @escaping @MainActor (ServerConnection) -> TerminalRuntimeAdapter
  ) {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: adapter)
  }

  private static func load(
    _ transport: SessionPersistenceTransport, epoch: String, methods: [String] = []
  ) async throws -> RemoteServersRuntime.LayoutLoad {
    let info = try JSONDecoder().decode(
      ServerInfo.self,
      from: JSONSerialization.data(
        withJSONObject: [
          "hostname": "mini", "home": "/remote-home", "os": "darwin",
          "methods": Array(ServerSessionService.methods) + methods, "hostDefaults": true,
        ]))
    let handshake = ServerHandshake(
      info: info, cursor: ServerChangeCursor(identity: transport.identity, revision: 1))
    let loaded = try await ServerSessionService.loadForwarded(
      client: .init(transport: transport), handshake: handshake, expectedEpoch: epoch)
    return (handshake, loaded.service, loaded.layout)
  }

  private func listing(
    _ id: UUID?, owner: ServerIdentity, connected: Bool = true,
    socket: String = "/fixture/first.sock", reason: String? = nil
  ) throws -> RemoteServersSnapshot {
    let servers: [[String: Any]] =
      id.map {
        var row: [String: Any] = [
          "id": $0.uuidString, "profileID": Stub.profileID.uuidString, "displayName": "Mini",
          "installationID": owner.serverID, "status": connected ? "connected" : "offline",
        ]
        if connected { row["endpoint"] = ["socketPath": socket, "epoch": owner.epoch] }
        if let reason { row["reason"] = ["code": reason] }
        return [row]
      } ?? []
    return try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(
        withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3], "servers": servers,
        ]))
  }

  private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected the graph transition to complete")
  }

  private func assertSuccess(_ result: ActionDispatchResult) {
    guard case .succeeded = result else { return XCTFail("Action failed: \(result)") }
  }

  private actor LocalRequestSpy: ServerServiceTransport {
    private(set) var requests = 0

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      requests += 1
      throw ServerServiceError.unsupported
    }
  }

  private actor Stub: ServerServiceTransport {
    static let profileID = UUID()
    private let rowID = UUID()
    private var revision = 8
    private(set) var waitRevisions: [UInt64] = []
    private(set) var addRequests = 0

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let result: [String: Any]
      let replyRevision: Int
      switch service["method"] as? String {
      case "server.info":
        replyRevision = 1
        result = [
          "hostname": "local", "home": "/home", "os": "darwin", "methods": ["servers.list"],
        ]
      case "servers.list":
        replyRevision = revision
        let rows: [[String: Any]] =
          revision == 8
          ? []
          : [
            [
              "id": rowID.uuidString, "profileID": Self.profileID.uuidString,
              "displayName": "Remote", "installationID": "remote", "status": "offline",
              "reason": ["code": "connection_lost"],
            ]
          ]
        result = ["local": ["hostname": "local", "protocolVersion": 3], "servers": rows]
      case "changes.wait":
        waitRevisions.append(try XCTUnwrap(payload["after"] as? NSNumber).uint64Value)
        if revision == 9 { try await Task.sleep(for: .seconds(30)) }
        revision = 9
        replyRevision = revision
        result = [:]
      case "servers.remove":
        replyRevision = revision
        result = [:]
      case "servers.add":
        addRequests += 1
        revision = 9
        throw ServerServiceError.disconnected
      default:
        XCTFail("Unexpected method")
        throw ServerServiceError.unsupported
      }
      let reply: [String: Any] = [
        "version": 1, "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "local", "epoch": "process"], "revision": replyRevision,
        "result": result,
      ]
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
  }
}
