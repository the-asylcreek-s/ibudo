import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testLayoutInventoryUsesStoreSelectionAndCanonicalFilters() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let intent = ["kind": "layout.get"]
    let full = try fixture.response(from: endpoint, request: Self.request(intent: intent))
    let window = try XCTUnwrap(full.data?["windows"]?.arrayValue?.first?.objectValue)
    XCTAssertEqual(window["focused_pane"], .string("pane:pane-one-a-1"))
    XCTAssertEqual(window["workspaces"]?.arrayValue?.count, 2)
    XCTAssertEqual(
      full.data?["context_generation"], .number(Double(fixture.identity.contextGeneration)))

    let filtered = try fixture.response(
      from: endpoint,
      request: Self.request(address: ["workspace_tab": "tab:tab-two-b"], intent: intent))
    let filteredWindow = filtered.data?["windows"]?.arrayValue?.first?.objectValue
    let workspaces = try XCTUnwrap(filteredWindow?["workspaces"]?.arrayValue)
    XCTAssertEqual(workspaces.count, 1)
    XCTAssertEqual(workspaces.first?.objectValue?["handle"], .string("workspace:workspace-two"))
    let tabs = try XCTUnwrap(workspaces.first?.objectValue?["tabs"]?.arrayValue)
    XCTAssertEqual(tabs.count, 1)
    let tab = try XCTUnwrap(tabs.first?.objectValue)
    XCTAssertEqual(tab["handle"], .string("tab:tab-two-b"))
    XCTAssertEqual(tab["selected"], .bool(false))
    XCTAssertEqual(
      tab["split_tree"], .object(["kind": .string("leaf"), "slot": .string("slot:slot-two-b-1")]))
    let pane = tab["slots"]?.arrayValue?.first?.objectValue?["panes"]?.arrayValue?.first
    XCTAssertEqual(pane?.objectValue?["handle"], .string("pane:pane-two-b-1"))

    let mismatch = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: ["workspace": "workspace:base", "workspace_tab": "tab:tab-two-b"], intent: intent))
    XCTAssertEqual(mismatch.error?.code, .targetNotFound)
  }

  func testLayoutPanesProjectTerminalIdentityAndManagedSSHConnection() throws {
    let fixture = LocalControlEndpointFixture()
    let profile = try SSHProfile(
      displayName: "Prod", address: "prod.example.test", createdAt: fixture.now,
      updatedAt: fixture.now)
    let tabStore = fixture.workspaceStore.selectedTabStore
    let launchIdentity = try SSHPaneLaunchIdentity(profile: profile)
    guard
      case .created(let connectedID) = tabStore.createSSHTerminalPane(
        launchIdentity: launchIdentity),
      case .created(let pendingID) = tabStore.createSSHTerminalPane(launchIdentity: launchIdentity)
    else { return XCTFail("Expected SSH pane fixtures") }
    XCTAssertTrue(tabStore.recordSSHTerminalProgramTitle("user@prod: ~", for: connectedID))
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "server", epoch: "epoch"), connectionID: "conn-1",
      generation: "gen-1", terminalID: "ssh-conn-1", profileID: profile.id.uuidString,
      profileRevision: profile.profileRevision)
    var withResource = try XCTUnwrap(
      tabStore.selectedTab?.paneContents.first { $0.id == connectedID })
    withResource.sshTerminalContext?.serverResource = resource
    tabStore.replacePaneContent(connectedID, with: withResource, in: tabStore.selectedTabID)

    let response = try fixture.response(
      from: fixture.endpoint(),
      request: Self.request(
        address: ["workspace_tab": "tab:tab-one-a"], intent: ["kind": "layout.get"]))
    let tab = response.data?["windows"]?.arrayValue?.first?.objectValue?["workspaces"]?
      .arrayValue?.first?.objectValue?["tabs"]?.arrayValue?.first?.objectValue
    var panes: [String: [String: LocalControlJSONValue]] = [:]
    for slot in tab?["slots"]?.arrayValue ?? [] {
      for pane in slot.objectValue?["panes"]?.arrayValue ?? [] {
        guard let object = pane.objectValue, case .string(let handle) = object["handle"]
        else { continue }
        panes[handle] = object
      }
    }

    XCTAssertEqual(
      panes["pane:pane-one-a-1"],
      [
        "handle": .string("pane:pane-one-a-1"), "index": .number(1), "kind": .string("terminal"),
        "title": .string("Terminal 1"), "title_override": .null,
        "fallback_title": .string("Terminal 1"), "terminal_id": .string("pane-one-a-1"),
      ])
    let connected = try XCTUnwrap(panes[LocalControlHandle.pane(connectedID.rawValue).rawValue])
    XCTAssertEqual(connected["kind"], .string("sshTerminal"))
    XCTAssertEqual(connected["title"], .string("~"), "Shell user@host prefixes are dropped")
    XCTAssertEqual(connected["ssh_label"], .string("Prod"))
    XCTAssertEqual(connected["terminal_id"], .string("ssh-conn-1"))
    XCTAssertEqual(connected["connection_id"], .string("conn-1"))
    XCTAssertEqual(connected["generation"], .string("gen-1"))
    let pending = try XCTUnwrap(panes[LocalControlHandle.pane(pendingID.rawValue).rawValue])
    XCTAssertEqual(pending["ssh_label"], .string("Prod"))
    XCTAssertEqual(pending["terminal_id"], .null)
    XCTAssertEqual(pending["connection_id"], .null)
    XCTAssertEqual(pending["generation"], .null)
  }

  func testSSHProfileInventoryProjectsOnlyPublicFields() throws {
    let fixture = LocalControlEndpointFixture()
    let profile = try SSHProfile(
      profileRevision: UInt64(Int64.max), displayName: "Example", address: "example.test",
      username: "private-user", port: 2222, isFavorite: true,
      createdAt: fixture.now, updatedAt: fixture.now)
    let tabStore = fixture.workspaceStore.selectedTabStore
    let launchIdentity = try SSHPaneLaunchIdentity(profile: profile)
    guard
      case .created(let livePaneID) = tabStore.createSSHTerminalPane(launchIdentity: launchIdentity)
    else { return XCTFail("Expected a live pane fixture") }
    XCTAssertTrue(tabStore.updateSSHTerminalProcessState(.running, for: livePaneID))
    guard
      case .created(let exitedPaneID) = tabStore.createSSHTerminalPane(
        launchIdentity: launchIdentity)
    else { return XCTFail("Expected an exited pane fixture") }
    XCTAssertTrue(tabStore.updateSSHTerminalProcessState(.exited, for: exitedPaneID))
    let invalidID = UUID()
    let invalid = try SSHProfilesInvalidRowInput(profileID: invalidID, reasonCodes: [.emptyAddress])
    var endpoint = fixture.endpoint()
    endpoint.sshProfilesSnapshot = {
      .loaded(SSHProfilesLoadedSnapshot(validProfiles: [profile], invalidProfiles: [invalid]))
    }

    let response = try fixture.response(
      from: endpoint, request: Self.request(intent: ["kind": "ssh.profiles.list"]))
    XCTAssertEqual(response.data?["snapshot_state"], .string("loaded"))
    let profiles = try XCTUnwrap(response.data?["profiles"]?.arrayValue)
    XCTAssertEqual(
      profiles.first,
      .object([
        "profile_id": .string(profile.id.uuidString),
        "display_name": .string("Example"),
        "host_summary": .object(["host": .string("example.test"), "port": .number(2222)]),
        "favorite": .bool(true),
        "revision": .string(String(Int64.max)),
        "usable": .bool(true),
        "live_panes": .array([
          .object([
            "window": .string("window:main"),
            "workspace": .string("workspace:base"),
            "workspace_tab": .string("tab:tab-one-a"),
            "pane": .string(LocalControlHandle.pane(livePaneID.rawValue).rawValue),
          ])
        ]),
      ]))
    XCTAssertEqual(profiles.last?.objectValue?["profile_id"], .string(invalidID.uuidString))
    XCTAssertEqual(profiles.last?.objectValue?["usable"], .bool(false))
  }

  func testCreateReturnsAddressableTabWhenAPeerAddsATabAndPreservesStaleGenerationError() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(
        registry: try ActionRegistry(descriptors: [
          LocalControlEndpointFixture.descriptor(id: "workspace_tab.create", fields: [:]),
          LocalControlEndpointFixture.descriptor(id: "workspace_tab.select", fields: [:]),
        ])),
      runAction: { request, _, _ in
        guard request.id == "workspace_tab.create" else {
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
        let tabs = fixture.workspaceStore.selectedTabStore
        _ = tabs.createTab()
        _ = tabs.createTab(select: false)
        fixture.identity.advanceContextGeneration()
        guard let tab = tabs.selectedTab, let pane = tab.paneContents.first?.id else {
          XCTFail("Expected a tab and pane for the create receipt")
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
        return .succeeded(
          ActionDispatchReceipt(
            actionID: request.id,
            details: ["workspace_tab_id": .string(tab.id.rawValue), "pane_id": .string(pane.rawValue)]))
      })
    var address = fixture.validTabAddress()
    let created = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: address, intent: ["kind": "action.run", "action_id": "workspace_tab.create"]))
    XCTAssertEqual(created.target?["workspace_tab"], "tab:tab-one-a")
    let handles = try XCTUnwrap(created.data?["created_handles"]?.objectValue)
    let tab = try XCTUnwrap(fixture.workspaceStore.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first?.id)
    XCTAssertEqual(handles["workspace_tab"], .string(LocalControlHandle.tab(tab.id.rawValue).rawValue))
    XCTAssertEqual(handles["pane"], .string(LocalControlHandle.pane(pane.rawValue).rawValue))
    guard case .string(let returnedTab) = handles["workspace_tab"] else {
      return XCTFail("Expected a returned tab handle")
    }
    address["workspace_tab"] = returnedTab
    address.removeValue(forKey: "origin_workspace_tab")
    let select = ["kind": "action.run", "action_id": "workspace_tab.select"]
    let stale = try fixture.response(
      from: endpoint, request: Self.request(address: address, intent: select))
    XCTAssertEqual(stale.error?.code, .staleRequest)
    XCTAssertEqual(stale.error?.diagnosticCode, "context_generation_mismatch")
    address["context_generation"] = fixture.identity.contextGeneration
    let success = try fixture.response(
      from: endpoint, request: Self.request(address: address, intent: select))
    XCTAssertTrue(success.ok)
    XCTAssertNil(success.data?["created_handles"])
  }

  func testSplitReturnsCreatedPaneAndSlotInProjectedTree() throws {
    let fixture = LocalControlEndpointFixture()
    let store = fixture.workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let reserved = store.reservePlaceholderPaneIdentity(for: tab.id)
    var layout = tab.layoutState
    layout.root = .split(
      SerializedSplitLayoutBranch(
        id: "branch", axis: .horizontal, ratio: 0.5, first: layout.root,
        second: .leaf(slotID: reserved.slotID)))
    layout.slotRecords.append(
      PaneSlotRecord(
        id: reserved.slotID, contentIDs: [reserved.paneContent.id],
        selectedContentID: reserved.paneContent.id, createdAt: fixture.now, updatedAt: fixture.now))
    layout.selectedSlotID = reserved.slotID
    // Another caller's pane lands in the tab while the split is answered.
    let other = store.reservePlaceholderPaneIdentity(for: tab.id)
    var crowded = layout
    crowded.slotRecords[crowded.slotRecords.count - 1].contentIDs.append(other.paneContent.id)
    let registry = try ActionRegistry(descriptors: [
      LocalControlEndpointFixture.descriptor(id: "pane.split_right", fields: [:])
    ])
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: registry),
      runAction: { request, _, _ in
        guard case .created(let createdID) = store.createLocalTerminalPane(
          in: tab.id, paneID: reserved.paneContent.id)
        else {
          XCTFail("Expected split pane")
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
        XCTAssertEqual(createdID, reserved.paneContent.id)
        XCTAssertEqual(store.applyBonsplitLayoutSnapshot(layout, to: tab.id), .applied(tab.id))
        guard case .created(let otherID) = store.createLocalTerminalPane(
          in: tab.id, paneID: other.paneContent.id)
        else {
          XCTFail("Expected concurrent pane")
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
        XCTAssertEqual(otherID, other.paneContent.id)
        XCTAssertEqual(store.applyBonsplitLayoutSnapshot(crowded, to: tab.id), .applied(tab.id))
        return .succeeded(
          ActionDispatchReceipt(
            actionID: request.id,
            details: ["pane_id": .string(reserved.paneContent.id.rawValue)]))
      })
    let split = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "action.run", "action_id": "pane.split_right"]))
    let handles = try XCTUnwrap(split.data?["created_handles"]?.objectValue)
    XCTAssertEqual(split.target?["pane"], "pane:pane-one-a-1")
    XCTAssertEqual(
      handles["pane"], .string(LocalControlHandle.pane(reserved.paneContent.id.rawValue).rawValue))

    let inventory = try fixture.response(
      from: endpoint, request: Self.request(intent: ["kind": "layout.get"]))
    let window = inventory.data?["windows"]?.arrayValue?.first?.objectValue
    let workspace = window?["workspaces"]?.arrayValue?.first?.objectValue
    let readTab = workspace?["tabs"]?.arrayValue?.first?.objectValue
    let tree = readTab?["split_tree"]?.objectValue
    XCTAssertEqual(tree?["kind"], .string("split"))
    XCTAssertEqual(tree?["second"]?.objectValue?["slot"], handles["slot"])
    XCTAssertEqual(window?["focused_pane"], handles["pane"])
  }

  func testNewTerminalReturnsCreatedPaneAndItsSlot() throws {
    let fixture = LocalControlEndpointFixture()
    let store = fixture.workspaceStore.selectedTabStore
    let tab = try XCTUnwrap(store.selectedTab)
    let created = store.reservePlaceholderPaneIdentity(for: tab.id).paneContent
    var layout = tab.layoutState
    let slot = try XCTUnwrap(layout.slotRecords.first).id
    layout.slotRecords[0].contentIDs.append(created.id)
    let registry = try ActionRegistry(descriptors: [
      LocalControlEndpointFixture.descriptor(id: "terminal.new_pane", fields: [:])
    ])
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: registry),
      runAction: { request, _, _ in
        guard case .created(let createdID) = store.createLocalTerminalPane(
          in: tab.id, paneID: created.id)
        else {
          XCTFail("Expected created pane")
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
        XCTAssertEqual(createdID, created.id)
        XCTAssertEqual(store.applyBonsplitLayoutSnapshot(layout, to: tab.id), .applied(tab.id))
        return .succeeded(
          ActionDispatchReceipt(
            actionID: request.id, details: ["pane_id": .string(created.id.rawValue)]))
      })

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validTabAddress(),
        intent: ["kind": "action.run", "action_id": "terminal.new_pane"]))

    let handles = try XCTUnwrap(response.data?["created_handles"]?.objectValue)
    XCTAssertEqual(handles["pane"], .string(LocalControlHandle.pane(created.id.rawValue).rawValue))
    XCTAssertEqual(handles["slot"], .string(LocalControlHandle.slot(slot.rawValue).rawValue))
  }
}

extension LocalControlEndpointTests {
  func testLayoutSocketResponseLimitAllowsLargeLayoutsAndPreservesRequestID() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let fixture = LocalControlEndpointFixture()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    let endpoint = try LocalControlEndpointRuntime.start(
      store: store,
      identity: fixture.identity,
      workspaceStore: fixture.workspaceStore,
      dispatcher: ActionDispatcher(registry: LocalControlEndpointFixture.registry()),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      bundleID: "com.ibudo.tests",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.endpointCapabilityStrings,
      actions: []
    )
    defer { endpoint.stop() }
    let record = try XCTUnwrap(store.readDiscoveryRecord())
    let request = try JSONSerialization.data(
      withJSONObject: Self.request(intent: ["kind": "layout.get"], requestID: "large-layout"))

    for _ in 0..<200 {
      _ = fixture.workspaceStore.selectedTabStore.createTab()
    }
    let large = try await LocalControlSocketServer.sendOneRequest(
      to: record.socketPath, request: request)
    XCTAssertTrue(large.ok)
    XCTAssertGreaterThan(large.encoded().count, 64 * 1024)

    for _ in 0..<1_000 {
      _ = fixture.workspaceStore.selectedTabStore.createTab()
    }
    let response = try await LocalControlSocketServer.sendOneRequest(
      to: record.socketPath, request: request)
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .responseTooLarge)
    XCTAssertEqual(response.requestID, "large-layout")
  }

  func testRuntimeSocketCreatesInUnselectedWorkspaceAndRoutesReturnedPane() async throws {
    let directory = try LocalControlEndpointTestDirectory()
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid())
    )
    let profile = try SSHProfile(
      displayName: "Fixture", address: "ssh.example.test", createdAt: Date(), updatedAt: Date())
    let profiles = SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] })
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profiles,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      localControlDiscoveryStore: store
    )
    defer { runtime.sessionLifecycleRuntimeCoordinator.applicationWillTerminate() }
    // The split is made by the server: this stands in for it and for the rows it sends back.
    _ = runtime.paneCreateServer
    let record = try XCTUnwrap(store.readDiscoveryRecord())
    guard record.pid == getpid(),
      record.instanceID == runtime.localControlRuntimeIdentity.instanceID
    else {
      return XCTFail("The published socket must belong to the test runtime")
    }
    let initialWorkspace = runtime.workspaceStore.selectedWorkspaceID
    guard case .created(let hiddenID) = runtime.workspaceStore.createWorkspace(name: "Hidden")
    else {
      return XCTFail("Expected workspace creation to succeed")
    }
    _ = runtime.selectWorkspace(initialWorkspace)
    XCTAssertNotEqual(runtime.workspaceStore.selectedWorkspaceID, hiddenID)
    let hidden = try XCTUnwrap(runtime.workspaceStore.workspaces.first { $0.id == hiddenID })
    let originalTab = try XCTUnwrap(hidden.tabStore.selectedTab)
    let workspaceHandle = LocalControlHandle.workspace(hiddenID.rawValue).rawValue
    var address: [String: Any] = ["workspace": workspaceHandle, "app_boot_id": record.appBootID]

    func call(_ intent: [String: Any], address: [String: Any]? = nil) async throws
      -> LocalControlResponse
    {
      let response = try await LocalControlSocketServer.sendOneRequest(
        to: record.socketPath,
        request: JSONSerialization.data(
          withJSONObject: Self.request(address: address, intent: intent))
      )
      XCTAssertTrue(response.ok, String(describing: response.error))
      return response
    }

    await profiles.waitForPendingLoadForTesting()
    let list = try await call(["kind": "ssh.profiles.list"])
    XCTAssertEqual(
      list.data?["profiles"]?.arrayValue?.first?.objectValue?["profile_id"],
      .string(profile.id.uuidString)
    )

    let layout = try await call(["kind": "layout.get"], address: ["workspace": workspaceHandle])
    let window = try XCTUnwrap(layout.data?["windows"]?.arrayValue?.first?.objectValue)
    let workspace = try XCTUnwrap(window["workspaces"]?.arrayValue?.first?.objectValue)
    XCTAssertEqual(workspace["selected"], .bool(false))
    let layoutTab = workspace["tabs"]?.arrayValue?.first?.objectValue
    address["workspace_tab"] = try Self.wireString(layoutTab?["handle"])
    address["context_generation"] = try Self.wireGeneration(layout)
    let created = try await call(
      ["kind": "action.run", "action_id": "workspace_tab.create"], address: address)
    let tabHandles = try XCTUnwrap(created.data?["created_handles"]?.objectValue)
    XCTAssertEqual(tabHandles["workspace"], .string(workspaceHandle))
    let tabHandle = try Self.wireString(tabHandles["workspace_tab"])
    guard case .tab(let rawTabID) = try LocalControlHandle.parse(tabHandle) else {
      return XCTFail("Expected a canonical tab handle")
    }
    let tabID = WorkspaceTabID(rawTabID)
    XCTAssertNotEqual(tabID, originalTab.id)
    XCTAssertTrue(hidden.tabStore.tabs.contains { $0.id == tabID })

    _ = runtime.selectWorkspace(hiddenID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: hidden.tabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = try XCTUnwrap(projection.bonsplitSurface(for: tabID))

    address["workspace_tab"] = tabHandle
    address["pane"] = try Self.wireString(tabHandles["pane"])
    let beforeSplit = try await call(["kind": "layout.get"], address: ["workspace_tab": tabHandle])
    address["context_generation"] = try Self.wireGeneration(beforeSplit)
    let split = try await call(
      ["kind": "action.run", "action_id": "pane.split_right"], address: address)
    let paneHandles = try XCTUnwrap(split.data?["created_handles"]?.objectValue)
    let paneHandle = try Self.wireString(paneHandles["pane"])
    XCTAssertNotEqual(paneHandle, address["pane"] as? String)
    XCTAssertEqual(paneHandles["workspace_tab"], .string(tabHandle))

    let channel = recordPaneTitleCommands(on: runtime)
    address["pane"] = paneHandle
    let afterSplit = try await call(["kind": "layout.get"], address: ["workspace_tab": tabHandle])
    address["context_generation"] = try Self.wireGeneration(afterSplit)
    let rename = try await call(
      ["kind": "action.run", "action_id": "pane.rename", "payload": ["title": "Split target"]],
      address: address
    )
    XCTAssertEqual(rename.target?["pane"], paneHandle)
    XCTAssertEqual(channel.sent, [
      .init(operation: "pane.rename", arguments: [
        "paneID": String(paneHandle.dropFirst("pane:".count)), "title": "Split target",
      ]),
    ])
    let tab = try XCTUnwrap(hidden.tabStore.tabs.first { $0.id == tabID })
    XCTAssertFalse(tab.paneContents.contains { $0.titleOverride == "Split target" })
  }

  private static func wireString(_ value: LocalControlJSONValue?) throws -> String {
    guard case .string(let value) = value else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return value
  }

  private static func wireGeneration(_ response: LocalControlResponse) throws -> Int {
    guard case .number(let generation) = response.data?["context_generation"] else {
      throw LocalControlRequestError(code: .invalidRequest)
    }
    return Int(generation)
  }
}
